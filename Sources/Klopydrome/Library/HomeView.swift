import SwiftUI
import NavidromeClient

struct HomeView: View {
    @Environment(AppState.self) private var app

    enum Shelf: String, CaseIterable, Identifiable {
        case recent = "Recently Played"
        case new = "Recently Added"
        case frequent = "Most Played"
        case starred = "Favorite Albums"
        case random = "For You"

        var listType: AlbumListType {
            switch self {
            case .recent: return .recent
            case .new: return .newest
            case .frequent: return .frequent
            case .starred: return .starred
            case .random: return .random
            }
        }
        var id: String { rawValue }

        var localizedTitle: String {
            rawValue.localized
        }
    }

    private enum HomeFetchResult {
        case shelf(Shelf, [SubsonicAlbum], String?)
        case starred(artists: [Artist], albums: [SubsonicAlbum], songs: [SubsonicSong])
    }

    @State private var loading = true
    @State private var loadingShelves: Set<Shelf> = []

    var body: some View {
        let validOfflineAlbumIDs: Set<String>? = app.isOfflineSession ? app.offlinePlayableAlbumIDs : nil
        let hasPlayableShelves = Shelf.allCases.contains { shelf in
            let raw = app.library.homeShelves[shelf.listType] ?? []
            if let validIDs = validOfflineAlbumIDs {
                return raw.contains { validIDs.contains($0.id) }
            }
            return !raw.isEmpty
        }

        if app.isManualOffline || (app.isOfflineSession && !hasPlayableShelves) {
            OfflineHomeView()
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 32) {
                    HomeQuickAccessSection(loading: loading && app.library.homeShelves.isEmpty)

                    ForEach(Shelf.allCases) { shelf in
                        let rawAlbums = app.library.homeShelves[shelf.listType] ?? []
                        let albums = validOfflineAlbumIDs.map { validIDs in
                            rawAlbums.filter { validIDs.contains($0.id) }
                        } ?? rawAlbums
                        let hasError = !app.isOfflineSession && app.library.homeShelfErrors[shelf.listType] != nil
                        let isLoading = !app.isOfflineSession && (loadingShelves.contains(shelf) || (loading && albums.isEmpty))
                        if !albums.isEmpty || isLoading || hasError {
                            albumShelf(
                                shelf,
                                albums: albums,
                                error: app.isOfflineSession ? nil : app.library.homeShelfErrors[shelf.listType]
                            )
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 24)
            }
            .scrollClipDisabled()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .refreshable { await load() }
            .task(id: "\(app.isOnline)|\(app.sessionGeneration)") {
                if app.isOnline {
                    await loadIfNeeded()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .foregroundRefreshRequested)) { _ in
                if app.isOnline {
                    Task { await load() }
                }
            }
        }
    }

    private func shelfHeader(_ shelf: Shelf) -> some View {
        HStack(spacing: 6) {
            Text(shelf.localizedTitle)
                .font(.title2.bold())
            Spacer()
            if loadingShelves.contains(shelf) {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                Task { await reloadShelf(shelf) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(minWidth: 30, minHeight: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(AMColor.accent)
            .hoverBrighten()
            .accessibilityLabel("Refresh".localized)
            .help("Refresh".localized)
        }
    }

    private func albumShelf(_ shelf: Shelf, albums: [SubsonicAlbum], error: String?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            shelfHeader(shelf)

            if albums.isEmpty && (loading || loadingShelves.contains(shelf)) {
                SkeletonCardShelf(count: 6, cardSize: 165, spacing: 18)
            } else if let error {
                retryRow(shelf, error: error)
            } else {
                HorizontalShelf(spacing: 18) {
                    ForEach(albums) { album in
                        AlbumCard(album: album)
                            .equatable()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                app.openAlbumInLibrary(album)
                            }
                            .accessibilityAddTraits(.isButton)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
            }
        }
    }

    private func retryRow(_ shelf: Shelf, error: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Failed to load".localized)
                .font(.callout.weight(.semibold))
            Text(error)
                .font(.caption)
                .foregroundStyle(AMColor.secondaryText)
                .lineLimit(2)
            Button("Retry".localized) {
                Task { await reloadShelf(shelf) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(width: 220, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AMColor.surface))
    }

    private func loadIfNeeded() async {
        let hasAnyData = Shelf.allCases.contains { shelf in
            !(app.library.homeShelves[shelf.listType] ?? []).isEmpty
        }
        guard !app.library.homeShelvesLoaded || !hasAnyData else {
            loading = false
            loadingShelves.removeAll()
            return
        }
        await load()
    }

    private func fetchShelf(_ shelf: Shelf, client: SubsonicClient) async -> HomeFetchResult? {
        do {
            let albums = try await client.getAlbumList2(type: shelf.listType, size: 24)
            return .shelf(shelf, albums, nil)
        } catch {
            if error is CancellationError { return nil }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
                return nil
            }
            return .shelf(shelf, [], error.localizedDescription)
        }
    }

    private func fetchStarred(client: SubsonicClient) async -> HomeFetchResult? {
        guard let starred = try? await client.getStarred2() else { return nil }
        return .starred(artists: starred.artists, albums: starred.albums, songs: starred.songs)
    }

    private func load() async {
        guard let client = app.client else {
            loading = false
            return
        }
        let epoch = app.activeSessionEpoch
        if app.library.homeShelves.isEmpty { loading = true }
        loadingShelves = Set(Shelf.allCases)
        defer {
            loading = false
            loadingShelves.removeAll()
        }
        await withTaskGroup(of: HomeFetchResult?.self) { group in
            for shelf in Shelf.allCases {
                group.addTask { await fetchShelf(shelf, client: client) }
            }
            group.addTask { await fetchStarred(client: client) }

            var shelves: [AlbumListType: [SubsonicAlbum]] = [:]
            var errors: [AlbumListType: String] = [:]
            var artists: [Artist]?
            var albums: [SubsonicAlbum]?
            var songs: [SubsonicSong]?

            for await result in group {
                guard let result else { continue }
                switch result {
                case .shelf(let shelf, let albums, let error):
                    shelves[shelf.listType] = albums
                    if let error { errors[shelf.listType] = error }
                case .starred(let starredArtists, let starredAlbums, let starredSongs):
                    artists = starredArtists
                    albums = starredAlbums
                    songs = starredSongs
                }
            }

            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
            await applyHomeSnapshot(shelves: shelves, errors: errors, artists: artists, albums: albums, songs: songs)
        }
    }

    private func applyHomeSnapshot(
        shelves: [AlbumListType: [SubsonicAlbum]],
        errors: [AlbumListType: String],
        artists: [Artist]?,
        albums: [SubsonicAlbum]?,
        songs: [SubsonicSong]?
    ) async {
        app.updateHomeSnapshot(
            shelves: shelves,
            shelfErrors: errors,
            favoritesArtists: artists,
            favoritesAlbums: albums,
            favoritesSongs: songs
        )
        if shelves.values.contains(where: { !$0.isEmpty }) {
            await app.persistHomeShelvesToDisk()
        }
        if artists != nil || albums != nil || songs != nil {
            await app.persistFavoritesToDisk()
        }
    }

    private func reloadShelf(_ shelf: Shelf) async {
        guard let client = app.client else { return }
        let epoch = app.activeSessionEpoch
        loadingShelves.insert(shelf)
        defer { loadingShelves.remove(shelf) }
        do {
            let fetched = try await client.getAlbumList2(type: shelf.listType, size: 24)
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
            app.library.homeShelves[shelf.listType] = fetched
            app.library.homeShelfErrors[shelf.listType] = nil
            await app.persistHomeShelvesToDisk()
        } catch {
            if error is CancellationError || Task.isCancelled || app.activeSessionEpoch != epoch { return }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
            app.library.homeShelfErrors[shelf.listType] = error.localizedDescription
        }
    }
}