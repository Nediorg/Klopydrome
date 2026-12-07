import SwiftUI
import NavidromeClient

private enum HomeQuickAccessItem: Identifiable, Equatable {
    case playlist(PlaylistSummary)
    case artist(Artist)
    case album(SubsonicAlbum)

    var id: String {
        switch self {
        case .playlist(let playlist): return "p-\(playlist.id)"
        case .artist(let artist): return "a-\(artist.id)"
        case .album(let album): return "al-\(album.id)"
        }
    }

    static func == (lhs: HomeQuickAccessItem, rhs: HomeQuickAccessItem) -> Bool {
        lhs.id == rhs.id
    }
}

struct HomeQuickAccessSection: View {
    @Environment(AppState.self) private var app
    var loading: Bool = false

    var body: some View {
        let items = quickAccessItems
        if loading && items.isEmpty {
            skeletonSection
        } else if !items.isEmpty {
            contentSection(items)
        }
    }

    private var skeletonSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick Access".localized)
                .font(.title3.bold())

            skeletonGrid(forMask: false)
                .shimmering()
                .mask {
                    skeletonGrid(forMask: true)
                }
        }
    }

    private func skeletonGrid(forMask: Bool) -> some View {
        ContentPillGrid {
            ForEach(0..<8, id: \.self) { _ in
                SkeletonPillCard(forMask: forMask)
            }
        }
    }

    private func contentSection(_ items: [HomeQuickAccessItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick Access".localized)
                .font(.title3.bold())

            ContentPillGrid {
                ForEach(items) { item in
                    switch item {
                    case .playlist(let playlist):
                        PlaylistPillCard(playlist: playlist) {
                            app.openPlaylist(playlist)
                        }
                    case .artist(let artist):
                        ArtistPillCard(artist: artist) {
                            app.openArtistInLibrary(artist)
                        }
                    case .album(let album):
                        AlbumPillCard(album: album) {
                            app.openAlbumInLibrary(album)
                        }
                    }
                }
            }
        }
    }

    private var quickAccessItems: [HomeQuickAccessItem] {
        let validAlbumIDs: Set<String>? = app.isOfflineSession ? app.offlinePlayableAlbumIDs : nil
        let recents = resolveRecentItems(validAlbumIDs: validAlbumIDs)
        let favorites = resolveFavoriteItems(validAlbumIDs: validAlbumIDs)
        let frequent = resolveFrequentItems(validAlbumIDs: validAlbumIDs)
        let newest = resolveNewestItems(validAlbumIDs: validAlbumIDs)

        var row1: [HomeQuickAccessItem] = []
        var row2: [HomeQuickAccessItem] = []
        var seenIDs = Set<String>()

        func tryAdd(to row: inout [HomeQuickAccessItem], item: HomeQuickAccessItem, limit: Int = 4) -> Bool {
            guard row.count < limit, !seenIDs.contains(item.id) else { return false }
            seenIDs.insert(item.id)
            row.append(item)
            return true
        }

        for item in recents {
            _ = tryAdd(to: &row1, item: item)
        }

        for item in favorites {
            _ = tryAdd(to: &row2, item: item)
        }

        let backfillPool = frequent + newest

        for item in backfillPool where row1.count < 4 {
            _ = tryAdd(to: &row1, item: item)
        }

        for item in backfillPool where row2.count < 4 {
            _ = tryAdd(to: &row2, item: item)
        }

        if row1.count < 4 {
            for item in favorites where row1.count < 4 {
                _ = tryAdd(to: &row1, item: item)
            }
        }
        if row2.count < 4 {
            for item in recents where row2.count < 4 {
                _ = tryAdd(to: &row2, item: item)
            }
        }

        return row1 + row2
    }

    private func filterOfflineAlbums(_ albums: [SubsonicAlbum], validAlbumIDs: Set<String>?) -> [SubsonicAlbum] {
        guard let validAlbumIDs else { return albums }
        return albums.filter { validAlbumIDs.contains($0.id) }
    }

    private func resolveRecentItems(validAlbumIDs: Set<String>?) -> [HomeQuickAccessItem] {
        var items: [HomeQuickAccessItem] = []
        let allPlaylists = app.library.playlists
        let recentPlayedAlbums = filterOfflineAlbums(
            app.library.homeShelves[.recent] ?? [],
            validAlbumIDs: validAlbumIDs
        )

        let maxPlaylists = recentPlayedAlbums.isEmpty ? 4 : 2
        var playlistCount = 0
        for id in app.recentPlaylistIDs {
            if let playlist = allPlaylists.first(where: { $0.id == id }) {
                items.append(.playlist(playlist))
                playlistCount += 1
                if playlistCount >= maxPlaylists { break }
            }
        }

        for album in recentPlayedAlbums {
            items.append(.album(album))
        }

        return items
    }

    private func resolveFavoriteItems(validAlbumIDs: Set<String>?) -> [HomeQuickAccessItem] {
        var items: [HomeQuickAccessItem] = []

        let starredAlbums = filterOfflineAlbums(
            !app.library.favoritesAlbums.isEmpty
                ? app.library.favoritesAlbums
                : (app.library.homeShelves[.starred] ?? []),
            validAlbumIDs: validAlbumIDs
        )
        let hasOtherFavorites = !app.library.favoritesArtists.isEmpty || !starredAlbums.isEmpty
        let maxFollowed = hasOtherFavorites ? 2 : 4
        var followedCount = 0
        for id in app.followedPlaylistIDs {
            if let playlist = app.library.playlists.first(where: { $0.id == id }) {
                items.append(.playlist(playlist))
                followedCount += 1
                if followedCount >= maxFollowed { break }
            }
        }

        for artist in app.library.favoritesArtists {
            items.append(.artist(artist))
        }

        for album in starredAlbums {
            items.append(.album(album))
        }

        return items
    }

    private func resolveFrequentItems(validAlbumIDs: Set<String>?) -> [HomeQuickAccessItem] {
        let frequent = filterOfflineAlbums(app.library.homeShelves[.frequent] ?? [], validAlbumIDs: validAlbumIDs)
        return frequent.map { .album($0) }
    }

    private func resolveNewestItems(validAlbumIDs: Set<String>?) -> [HomeQuickAccessItem] {
        let newest = filterOfflineAlbums(
            app.library.homeShelves[.newest] ?? app.library.recentAlbums,
            validAlbumIDs: validAlbumIDs
        )
        return newest.map { .album($0) }
    }
}
