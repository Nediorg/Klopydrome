import Foundation
import NavidromeClient
import Observation

@MainActor
@Observable
final class LibraryCache {
    var albums: [SubsonicAlbum] = []
    var albumsAllLoaded = false
    var recentAlbums: [SubsonicAlbum] = []
    var recentAllLoaded = false
    var artistIndexes: [ArtistIndex] = []
    var favoritesArtists: [Artist] = []
    var favoritesAlbums: [SubsonicAlbum] = []
    var favoritesSongs: [SubsonicSong] = []
    var playlists: [PlaylistSummary] = []
    private static let maxDetailCacheCapacity = 12

    @ObservationIgnored private var playlistDetailOrder: [String] = []
    var playlistDetails: [String: PlaylistDetail] = [:] {
        didSet {
            for key in pruneOrder(Set(playlistDetails.keys), order: &playlistDetailOrder) {
                playlistDetails.removeValue(forKey: key)
            }
        }
    }

    func recordPlaylistDetailAccess(_ id: String) {
        touchLRU(&playlistDetailOrder, key: id)
    }

    @ObservationIgnored private var albumDetailOrder: [String] = []
    var albumDetails: [String: AlbumDetail] = [:] {
        didSet {
            for key in pruneOrder(Set(albumDetails.keys), order: &albumDetailOrder) {
                albumDetails.removeValue(forKey: key)
            }
        }
    }

    func recordAlbumDetailAccess(_ id: String) {
        touchLRU(&albumDetailOrder, key: id)
    }

    @ObservationIgnored private var artistDetailOrder: [String] = []
    var artistDetails: [String: ArtistDetail] = [:] {
        didSet {
            for key in pruneOrder(Set(artistDetails.keys), order: &artistDetailOrder) {
                artistDetails.removeValue(forKey: key)
            }
        }
    }

    func recordArtistDetailAccess(_ id: String) {
        touchLRU(&artistDetailOrder, key: id)
    }

    private func pruneOrder(_ currentKeys: Set<String>, order: inout [String]) -> [String] {
        order.removeAll { !currentKeys.contains($0) }
        for key in currentKeys where !order.contains(key) {
            order.append(key)
        }
        var evicted: [String] = []
        while order.count > Self.maxDetailCacheCapacity {
            evicted.append(order.removeFirst())
        }
        return evicted
    }

    private func touchLRU(_ order: inout [String], key: String) {
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
            order.append(key)
        }
    }
    var songs: [SubsonicSong] = []
    var homeShelves: [AlbumListType: [SubsonicAlbum]] = [:]
    var homeShelfErrors: [AlbumListType: String] = [:]

    var albumsLoaded = false
    var recentAlbumsLoaded = false
    var artistIndexesLoaded = false
    var favoritesLoaded = false
    var playlistsLoaded = false
    var songsLoaded = false
    var homeShelvesLoaded = false

    func invalidateForScan() {
        albumDetails = [:]
        playlistDetails = [:]
        artistDetails = [:]
        albumsLoaded = false
        recentAlbumsLoaded = false
        artistIndexesLoaded = false
        favoritesLoaded = false
        playlistsLoaded = false
        songsLoaded = false
        homeShelvesLoaded = false
    }

    func findArtist(named name: String) -> Artist? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for index in artistIndexes {
            if let match = index.artist?.first(where: {
                $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
            }) {
                return match
            }
        }
        return favoritesArtists.first(where: {
            $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        })
    }
}

extension AppState {
    @MainActor
    func updateHomeSnapshot(
        shelves: [AlbumListType: [SubsonicAlbum]],
        shelfErrors: [AlbumListType: String],
        favoritesArtists: [Artist]?,
        favoritesAlbums: [SubsonicAlbum]?,
        favoritesSongs: [SubsonicSong]? = nil
    ) {
        var mergedShelves = library.homeShelves
        var mergedErrors: [AlbumListType: String] = [:]
        var succeededCount = 0
        for (type, albums) in shelves {
            if let error = shelfErrors[type] {
                if albums.isEmpty, let existing = library.homeShelves[type], !existing.isEmpty {
                    mergedShelves[type] = existing
                } else {
                    mergedShelves[type] = albums
                    mergedErrors[type] = error
                }
            } else {
                mergedShelves[type] = albums
                succeededCount += 1
            }
        }
        library.homeShelves = mergedShelves
        library.homeShelfErrors = mergedErrors
        if let favoritesArtists {
            library.favoritesArtists = favoritesArtists
        }
        if let favoritesAlbums {
            library.favoritesAlbums = favoritesAlbums
        }
        if let favoritesSongs {
            library.favoritesSongs = favoritesSongs
        }
        if succeededCount > 0 || !mergedShelves.values.allSatisfy(\.isEmpty) {
            library.homeShelvesLoaded = true
        }
        if favoritesArtists != nil || favoritesAlbums != nil || favoritesSongs != nil {
            library.favoritesLoaded = true
        }
    }
}
