import SwiftUI
import NavidromeClient

struct SongsView: View {
    @Environment(AppState.self) private var app

    private let chunkSize = 500

    private var songs: [SubsonicSong] { app.library.songs }
    private var displaySongs: [SubsonicSong] {
        if !processedSongs.isEmpty {
            return processedSongs
        }
        if searchText.isEmpty && !favoritesOnly {
            return songs
        }
        return []
    }
    @State private var loading = true
    @State private var isLoadingMore = false
    @State private var loadError: String?
    @State private var favoritesOnly = false
    @State private var searchText = ""
    @State private var sortOrder: [KeyPathComparator<SubsonicSong>] = [
        KeyPathComparator(\.title, order: .forward),
    ]
    @State private var processedSongs: [SubsonicSong] = []
    @State private var listVersion = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var reprocessTask: Task<Void, Never>?
    @State private var loadTask: Task<Void, Never>?
    @State private var reprocessGeneration = 0
    @State private var reprocessDirty = false
    @State private var reprocessing = false
    @State private var columnCustomization = SongColumn.defaultCustomization()

    var body: some View {
        VStack(spacing: 0) {
            LibraryHeader(
                title: "",
                searchText: $searchText,
                isLoading: isLoadingMore,
                filteredCount: searchText.isEmpty ? nil : displaySongs.count,
                totalCount: searchText.isEmpty ? nil : songs.count
            ) {
                Picker("Show".localized, selection: $favoritesOnly) {
                    Text("All Songs".localized).tag(false)
                    Text("Favorites only".localized).tag(true)
                }
                .pickerStyle(.inline)
            }

            Group {
                if let loadError, songs.isEmpty {
                    DetailUnavailableView(
                        title: "Failed to load".localized,
                        systemImage: "wifi.exclamationmark",
                        message: loadError,
                        onRetry: { triggerReloadIfEvicted() }
                    )
                    .emptyStatePinnedToTop()
                } else if songs.isEmpty {
                    if loading {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        DetailUnavailableView(
                            title: "No Songs".localized,
                            systemImage: "music.note",
                            message: "Songs will appear here when they're in your library.".localized
                        )
                        .emptyStatePinnedToTop()
                    }
                } else if displaySongs.isEmpty {
                    if reprocessing || (!app.library.songsLoaded && loading) {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("Nothing Found".localized,
                                               systemImage: "magnifyingglass",
                                                description: Text("Try changing the query or filter settings.".localized))
                            .emptyStatePinnedToTop()
                    }
                } else {
                    SongTable(songs: displaySongs,
                              listVersion: listVersion,
                              sortOrder: $sortOrder,
                              columnCustomization: $columnCustomization)
                        .environment(app)
                }
            }

            if isLoadingMore && !displaySongs.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading remaining songs…".localized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(app.sessionGeneration)|\(app.isOfflineSession)") {
            await handleInitialOrSessionLoad()
        }
        .refreshable { await runLoad(isRefresh: true) }
        .onChange(of: app.library.songsLoaded) { _, loaded in
            guard !loaded, !isLoadingMore else { return }
            triggerReloadIfEvicted()
        }
        .onChange(of: app.library.songs) { _, _ in
            if app.library.songsLoaded && !isLoadingMore {
                reprocess()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .foregroundRefreshRequested)) { _ in
            if loadError != nil || !app.library.songsLoaded {
                triggerReloadIfEvicted()
            }
        }
        .onDisappear {
            loadTask?.cancel()
            searchTask?.cancel()
            reprocessTask?.cancel()
        }
        .onChange(of: searchText) { scheduleReprocess() }
        .onChange(of: favoritesOnly) { reprocess() }
        .onChange(of: sortOrder) { reprocess() }
    }

    private func reprocess() {
        guard !reprocessing else { reprocessDirty = true; return }
        let base = songs
        if base.isEmpty {
            processedSongs = []
            return
        }
        let onlyFav = favoritesOnly
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let order = sortOrder

        if !onlyFav, query.isEmpty, order.isEmpty {
            reprocessTask?.cancel()
            processedSongs = []
            reprocessing = false
            return
        }

        reprocessing = true
        let generation = reprocessGeneration + 1
        reprocessGeneration = generation
        var starredIDs: Set<String>?
        if onlyFav { starredIDs = Set(base.filter { app.isStarred($0) }.map(\.id)) }

        reprocessTask?.cancel()
        var snapshot: [SubsonicSong]? = base
        reprocessTask = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled, let source = snapshot else { return }
            snapshot = nil
            let result = Self.compute(source, favoritesOnly: onlyFav, starredIDs: starredIDs,
                                      query: query, sortOrder: order)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled, reprocessGeneration == generation else {
                    reprocessing = false
                    if reprocessDirty {
                        reprocessDirty = false
                        reprocess()
                    }
                    return
                }
                processedSongs = result
                listVersion &+= 1
                reprocessing = false
                if reprocessDirty {
                    reprocessDirty = false
                    reprocess()
                }
            }
        }
    }

    nonisolated private static func compute(
        _ source: [SubsonicSong], favoritesOnly: Bool, starredIDs: Set<String>?,
        query: String, sortOrder: [KeyPathComparator<SubsonicSong>]
    ) -> [SubsonicSong] {
        var list: [SubsonicSong]
        if favoritesOnly, let starred = starredIDs {
            list = source.filter { starred.contains($0.id) }
        } else {
            list = source
        }
        guard !Task.isCancelled else { return [] }
        if !query.isEmpty {
            let terms = query.split(separator: " ")
            list = list.filter { song in
                let title = song.title ?? ""
                let artist = song.artist ?? ""
                let album = song.album ?? ""
                return terms.allSatisfy { term in
                    title.localizedCaseInsensitiveContains(term) ||
                    artist.localizedCaseInsensitiveContains(term) ||
                    album.localizedCaseInsensitiveContains(term)
                }
            }
        }
        guard !Task.isCancelled else { return [] }
        if !sortOrder.isEmpty {
            list.sort(using: sortOrder)
        }
        return list
    }

    private func scheduleReprocess() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            reprocess()
        }
    }

    private func triggerReloadIfEvicted() {
        loadTask?.cancel()
        loadTask = Task { await handleInitialOrSessionLoad() }
    }
}

private extension SongsView {
    func handleInitialOrSessionLoad() async {
        let epoch = app.activeSessionEpoch
        if !app.library.songsLoaded && !app.isManualOffline {
            await app.restoreCachedSongsIfNeeded()
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
        }
        if !app.library.songsLoaded || app.isOfflineSession {
            await runLoad(isRefresh: false)
        } else {
            reprocess()
            loading = false
        }
    }

    func runLoad(isRefresh: Bool) async {
        loadTask?.cancel()
        let task = Task { await load(isRefresh: isRefresh) }
        loadTask = task
        await task.value
    }

    private func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func load(isRefresh: Bool = false) async {
        if app.isOfflineSession || app.client == nil {
            if app.isManualOffline || app.library.songs.isEmpty {
                app.library.songs = app.downloadedSongs
            }
            app.library.songsLoaded = true
            loadError = nil
            loading = false
            isLoadingMore = false
            reprocess()
            return
        }
        guard let client = app.client else {
            loading = false
            return
        }
        let epoch = app.activeSessionEpoch
        loadError = nil
        let refreshInPlace = isRefresh && !songs.isEmpty
        loading = songs.isEmpty
        isLoadingMore = true
        if isRefresh && !refreshInPlace {
            app.library.songs = []
            app.library.songsLoaded = false
        }
        defer {
            if app.activeSessionEpoch == epoch {
                loading = false
                isLoadingMore = false
            }
        }
        if refreshInPlace {
            await loadRefreshInPlace(client: client, epoch: epoch)
        } else {
            await loadIncremental(client: client, epoch: epoch)
        }
    }

    private func loadRefreshInPlace(client: SubsonicClient, epoch: UUID) async {
        var seen = Set<String>()
        var collected: [SubsonicSong] = []
        collected.reserveCapacity(songs.count)
        var offset = 0
        while !Task.isCancelled && app.activeSessionEpoch == epoch {
            let batch: [SubsonicSong]
            do {
                batch = try await client.search3(query: "", songCount: chunkSize, songOffset: offset).songs
            } catch {
                guard !Task.isCancelled, !isCancellationError(error), app.activeSessionEpoch == epoch else { break }
                loadError = error.localizedDescription
                break
            }
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { break }
            for song in batch where seen.insert(song.id).inserted {
                collected.append(song)
            }
            if batch.isEmpty || batch.count < chunkSize {
                app.library.songs = collected
                app.library.songsLoaded = true
                reprocess()
                await app.persistSongsToDisk()
                break
            }
            offset += batch.count
            await Task.yield()
        }
    }

    private func loadIncremental(client: SubsonicClient, epoch: UUID) async {
        var seen = Set(songs.map(\.id))
        var offset = songs.count
        var pendingBuffer: [SubsonicSong] = []
        var lastFlushTime = Date.distantPast
        var lastReprocessTime = Date.distantPast
        while !Task.isCancelled && app.activeSessionEpoch == epoch {
            let batch: [SubsonicSong]
            do {
                batch = try await client.search3(query: "", songCount: chunkSize, songOffset: offset).songs
            } catch {
                guard !Task.isCancelled, !isCancellationError(error), app.activeSessionEpoch == epoch else { break }
                flushPendingSongs(&pendingBuffer)
                loadError = error.localizedDescription
                break
            }
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { break }
            for song in batch where seen.insert(song.id).inserted {
                pendingBuffer.append(song)
            }
            let isFinal = batch.isEmpty || batch.count < chunkSize
            let now = Date()
            if isFinal {
                flushPendingSongs(&pendingBuffer)
                app.library.songsLoaded = true
                reprocess()
                await app.persistSongsToDisk()
                break
            }
            if !pendingBuffer.isEmpty && now.timeIntervalSince(lastFlushTime) >= 1.0 {
                flushPendingSongs(&pendingBuffer)
                lastFlushTime = now
                if now.timeIntervalSince(lastReprocessTime) >= 2.5 {
                    lastReprocessTime = now
                    reprocess()
                }
            }
            offset += batch.count
            await Task.yield()
        }
    }

    private func flushPendingSongs(_ buffer: inout [SubsonicSong]) {
        guard !buffer.isEmpty else { return }
        app.library.songs.append(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
        listVersion &+= 1
    }
}
