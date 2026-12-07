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

    private var playlistDetailCache = BoundedCache<PlaylistDetail>(capacity: maxDetailCacheCapacity)
    var playlistDetails: [String: PlaylistDetail] {
        get { playlistDetailCache.storage }
        set { playlistDetailCache.replace(newValue) }
    }

    func recordPlaylistDetailAccess(_ id: String) { playlistDetailCache.touch(id) }

    private var albumDetailCache = BoundedCache<AlbumDetail>(capacity: maxDetailCacheCapacity)
    var albumDetails: [String: AlbumDetail] {
        get { albumDetailCache.storage }
        set { albumDetailCache.replace(newValue) }
    }

    func recordAlbumDetailAccess(_ id: String) { albumDetailCache.touch(id) }

    private var artistDetailCache = BoundedCache<ArtistDetail>(capacity: maxDetailCacheCapacity)
    var artistDetails: [String: ArtistDetail] {
        get { artistDetailCache.storage }
        set { artistDetailCache.replace(newValue) }
    }

    func recordArtistDetailAccess(_ id: String) { artistDetailCache.touch(id) }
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
        if succeededCount > 0 || !mergedShelves.values.allSatisfy(\.isEmpty) {
            library.homeShelvesLoaded = true
        }
        replaceFavorites(artists: favoritesArtists, albums: favoritesAlbums, songs: favoritesSongs)
    }
}

struct BoundedCache<Value> {
    private let capacity: Int
    private var order: [String] = []
    private(set) var storage: [String: Value] = [:]

    init(capacity: Int) {
        self.capacity = capacity
    }

    mutating func replace(_ next: [String: Value]) {
        storage = next
        let keys = Set(next.keys)
        order.removeAll { !keys.contains($0) }
        for key in next.keys where !order.contains(key) {
            order.append(key)
        }
        while order.count > capacity {
            storage.removeValue(forKey: order.removeFirst())
        }
    }

    mutating func touch(_ key: String) {
        if let index = order.firstIndex(of: key) {
            order.remove(at: index)
            order.append(key)
        }
    }
}
