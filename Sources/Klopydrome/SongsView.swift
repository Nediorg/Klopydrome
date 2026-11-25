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
    @State private var reprocessGeneration = 0
    @State private var reprocessDirty = false
    @State private var reprocessing = false
    @State private var columnCustomization: TableColumnCustomization<SubsonicSong> = {
        var customization = TableColumnCustomization<SubsonicSong>()
        for column in SongColumn.allCases {
            customization[visibility: column.id] = SongColumn.defaults.contains(column) ? .visible : .hidden
        }
        return customization
    }()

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
                    LibraryUnavailableView(title: "Failed to load".localized,
                                           systemImage: "wifi.exclamationmark",
                                           message: loadError,
                                           retry: { Task { await load() } })
                        .emptyStatePinnedToTop()
                } else if songs.isEmpty {
                    if loading {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        LibraryUnavailableView(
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
        .task(id: app.sessionGeneration) {
            if !app.library.songsLoaded {
                await app.restoreCachedSongsIfNeeded()
            }
            reprocess()
            if !app.library.songsLoaded {
                await load()
            } else {
                loading = false
            }
        }
        .refreshable { await load(isRefresh: true) }
        .onReceive(NotificationCenter.default.publisher(for: .foregroundRefreshRequested)) { _ in
            if loadError != nil {
                Task { await load() }
            }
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

    private func songText(_ text: String?) -> String { text ?? "" }

    private func load(isRefresh: Bool = false) async {
        guard let client = app.client else { return }
        loadError = nil
        let refreshInPlace = isRefresh && !songs.isEmpty
        if isRefresh && !refreshInPlace {
            app.library.songs = []
            app.library.songsLoaded = false
        }
        loading = songs.isEmpty
        isLoadingMore = true
        defer {
            loading = false
            isLoadingMore = false
        }
        if refreshInPlace {
            await loadRefreshInPlace(client: client)
        } else {
            await loadIncremental(client: client)
        }
    }

    private func loadRefreshInPlace(client: SubsonicClient) async {
        var seen = Set<String>()
        var collected: [SubsonicSong] = []
        collected.reserveCapacity(songs.count)
        var offset = 0
        while !Task.isCancelled {
            let batch: [SubsonicSong]
            do {
                batch = try await client.search3(query: "", songCount: chunkSize, songOffset: offset).songs
            } catch {
                loadError = error.localizedDescription
                break
            }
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

    private func loadIncremental(client: SubsonicClient) async {
        var seen = Set(songs.map(\.id))
        var offset = songs.count
        var pendingBuffer: [SubsonicSong] = []
        var lastFlushTime = Date.distantPast
        var lastReprocessTime = Date.distantPast
        while !Task.isCancelled {
            let batch: [SubsonicSong]
            do {
                batch = try await client.search3(query: "", songCount: chunkSize, songOffset: offset).songs
            } catch {
                flushPendingSongs(&pendingBuffer)
                loadError = error.localizedDescription
                break
            }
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
