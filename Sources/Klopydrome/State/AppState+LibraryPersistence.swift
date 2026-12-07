import Foundation
import NavidromeClient

extension AppState {
    private static let playlistsMetadataKey = "library_tab_playlists"
    private static let recentAlbumsMetadataKey = "library_tab_recent_albums"
    private static let albumsMetadataKey = "library_tab_albums"
    private static let artistsMetadataKey = "library_tab_artists"
    private static let genresMetadataKey = "library_tab_genres"
    private static let songsMetadataKey = "library_tab_songs"
    private static let songsCompressedMetadataKey = "library_tab_songs.lzfse"
    private static let homeShelvesMetadataKey = "library_tab_home_shelves"
    private static let favoritesArtistsMetadataKey = "library_tab_favorites_artists"
    private static let favoritesAlbumsMetadataKey = "library_tab_favorites_albums"
    private static let favoritesSongsMetadataKey = "library_tab_favorites_songs"

    func restoreLibraryFromDiskCache() async {
        guard let cache else { return }
        let epoch = activeSessionEpoch
        async let playlistsAndAlbums: Void = restorePlaylistsAndAlbums(cache: cache, epoch: epoch)
        async let catalog: Void = restoreCatalogAndSongs(cache: cache, epoch: epoch)
        async let homeAndFavorites: Void = restoreHomeAndFavorites(cache: cache, epoch: epoch)
        _ = await (playlistsAndAlbums, catalog, homeAndFavorites)
    }

    private func readCached<T: Decodable & Sendable>(cache: CacheManager, key: String) async -> T? {
        guard let data = await cache.readData(for: .metadata, key: key) else { return nil }
        return await Task.detached(priority: .utility) {
            autoreleasepool { try? JSONDecoder().decode(T.self, from: data) }
        }.value
    }

    private func readCachedArray<T: Decodable & Sendable>(cache: CacheManager, key: String) async -> [T]? {
        guard let data = await cache.readData(for: .metadata, key: key) else { return nil }
        let items: [T]? = await Task.detached(priority: .utility) {
            autoreleasepool { try? JSONDecoder().decode([T].self, from: data) }
        }.value
        guard let items, !items.isEmpty else { return nil }
        return items
    }

    private func writeCached<T: Encodable & Sendable>(cache: CacheManager, key: String, value: T) async {
        let data: Data? = await Task.detached(priority: .utility) {
            autoreleasepool { try? JSONEncoder().encode(value) }
        }.value
        guard let data else { return }
        _ = try? await cache.write(data: data, to: .metadata, key: key)
    }

    private func restorePlaylistsAndAlbums(cache: CacheManager, epoch: UUID) async {
        let needPlaylists = library.playlists.isEmpty
        let needRecent = library.recentAlbums.isEmpty
        let needAlbums = library.albums.isEmpty
        async let playlists: [PlaylistSummary]? = needPlaylists
            ? readCachedArray(cache: cache, key: Self.playlistsMetadataKey) : nil
        async let recent: [SubsonicAlbum]? = needRecent
            ? readCachedArray(cache: cache, key: Self.recentAlbumsMetadataKey) : nil
        async let albums: [SubsonicAlbum]? = needAlbums
            ? readCachedArray(cache: cache, key: Self.albumsMetadataKey) : nil

        let loadedPlaylists = await playlists
        let loadedRecent = await recent
        let loadedAlbums = await albums
        guard activeSessionEpoch == epoch else { return }

        if let items = loadedPlaylists, library.playlists.isEmpty {
            library.playlists = items
            library.playlistsLoaded = true
        }
        if let items = loadedRecent, library.recentAlbums.isEmpty {
            library.recentAlbums = items
            library.recentAlbumsLoaded = true
        }
        if let items = loadedAlbums, library.albums.isEmpty {
            library.albums = items
            library.albumsLoaded = true
        }
    }

    private func restoreCatalogAndSongs(cache: CacheManager, epoch: UUID) async {
        let needArtists = library.artistIndexes.isEmpty
        let needGenres = availableGenres.isEmpty
        async let artists: [ArtistIndex]? = needArtists
            ? readCachedArray(cache: cache, key: Self.artistsMetadataKey) : nil
        async let genres: [Genre]? = needGenres
            ? readCachedArray(cache: cache, key: Self.genresMetadataKey) : nil

        let loadedArtists = await artists
        let loadedGenres = await genres
        guard activeSessionEpoch == epoch else { return }

        if let items = loadedArtists, library.artistIndexes.isEmpty {
            library.artistIndexes = items
            library.artistIndexesLoaded = true
        }
        if let items = loadedGenres, availableGenres.isEmpty {
            availableGenres = items
        }
    }

    func restoreCachedSongsIfNeeded() async {
        guard library.songs.isEmpty, let cache else { return }
        let epoch = activeSessionEpoch

        if let compressed = await cache.readData(for: .metadata, key: Self.songsCompressedMetadataKey),
           let items = await decodeCachedSongs(from: compressed, compressed: true) {
            applyRestoredSongs(items, epoch: epoch)
            return
        }
        if let legacyData = await cache.readData(for: .metadata, key: Self.songsMetadataKey),
           let items = await decodeCachedSongs(from: legacyData, compressed: false) {
            applyRestoredSongs(items, epoch: epoch)
        }
    }

    private func decodeCachedSongs(from data: Data, compressed: Bool) async -> [SubsonicSong]? {
        await Task.detached(priority: .utility) {
            autoreleasepool {
                let jsonData: Data
                if compressed {
                    guard let decompressed = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
                    jsonData = decompressed
                } else {
                    jsonData = data
                }
                guard let decoded = try? JSONDecoder().decode([SubsonicSong].self, from: jsonData),
                      !decoded.isEmpty else { return nil }
                return decoded.uniqued()
            }
        }.value
    }

    private func applyRestoredSongs(_ items: [SubsonicSong], epoch: UUID) {
        guard activeSessionEpoch == epoch, library.songs.isEmpty else { return }
        library.songs = items
        library.songsLoaded = true
    }

    private func restoreHomeAndFavorites(cache: CacheManager, epoch: UUID) async {
        let needShelves = library.homeShelves.isEmpty
        let needFavArtists = library.favoritesArtists.isEmpty
        let needFavAlbums = library.favoritesAlbums.isEmpty
        let needFavSongs = library.favoritesSongs.isEmpty
        async let rawShelves: [String: [SubsonicAlbum]]? = needShelves
            ? readCached(cache: cache, key: Self.homeShelvesMetadataKey) : nil
        async let favArtists: [Artist]? = needFavArtists
            ? readCachedArray(cache: cache, key: Self.favoritesArtistsMetadataKey) : nil
        async let favAlbums: [SubsonicAlbum]? = needFavAlbums
            ? readCachedArray(cache: cache, key: Self.favoritesAlbumsMetadataKey) : nil
        async let favSongs: [SubsonicSong]? = needFavSongs
            ? readCachedArray(cache: cache, key: Self.favoritesSongsMetadataKey) : nil

        let loadedShelves = await rawShelves
        let loadedFavArtists = await favArtists
        let loadedFavAlbums = await favAlbums
        let loadedFavSongs = await favSongs
        guard activeSessionEpoch == epoch else { return }

        if let raw = loadedShelves, !raw.isEmpty, library.homeShelves.isEmpty {
            let mapped = raw.compactMap { rawType, albums in
                AlbumListType(rawValue: rawType).map { ($0, albums) }
            }
            if !mapped.isEmpty {
                library.homeShelves = Dictionary(uniqueKeysWithValues: mapped)
            }
        }
        replaceFavorites(
            artists: library.favoritesArtists.isEmpty ? loadedFavArtists : nil,
            albums: library.favoritesAlbums.isEmpty ? loadedFavAlbums : nil,
            songs: library.favoritesSongs.isEmpty ? loadedFavSongs : nil,
            markLoaded: false
        )
    }

    func persistPlaylistsToDisk() async {
        guard let cache, !library.playlists.isEmpty else { return }
        await writeCached(cache: cache, key: Self.playlistsMetadataKey, value: library.playlists)
    }

    func persistRecentAlbumsToDisk() async {
        guard let cache, !library.recentAlbums.isEmpty else { return }
        await writeCached(cache: cache, key: Self.recentAlbumsMetadataKey, value: library.recentAlbums)
    }

    func persistAlbumsToDisk() async {
        guard let cache, !library.albums.isEmpty else { return }
        await writeCached(cache: cache, key: Self.albumsMetadataKey, value: library.albums)
    }

    func persistArtistsToDisk() async {
        guard let cache, !library.artistIndexes.isEmpty else { return }
        await writeCached(cache: cache, key: Self.artistsMetadataKey, value: library.artistIndexes)
    }

    func persistGenresToDisk() async {
        guard let cache, !availableGenres.isEmpty else { return }
        await writeCached(cache: cache, key: Self.genresMetadataKey, value: availableGenres)
    }

    func persistSongsToDisk() async {
        guard let cache, !library.songs.isEmpty else { return }
        let snapshot = library.songs
        let data: Data? = await Task.detached(priority: .utility) {
            autoreleasepool {
                guard let encoded = try? JSONEncoder().encode(snapshot.uniqued()) else { return nil }
                return try? (encoded as NSData).compressed(using: .lzfse) as Data
            }
        }.value
        guard let data else { return }
        do {
            try await cache.write(data: data, to: .metadata, key: Self.songsCompressedMetadataKey)
            await cache.removeFile(for: .metadata, key: Self.songsMetadataKey)
        } catch {
            return
        }
    }

    func persistHomeShelvesToDisk() async {
        guard let cache, !library.homeShelves.isEmpty else { return }
        let raw = Dictionary(uniqueKeysWithValues: library.homeShelves.map { ($0.key.rawValue, $0.value) })
        await writeCached(cache: cache, key: Self.homeShelvesMetadataKey, value: raw)
    }

    func persistFavoritesToDisk() async {
        guard let cache else { return }
        if !library.favoritesArtists.isEmpty {
            await writeCached(cache: cache, key: Self.favoritesArtistsMetadataKey, value: library.favoritesArtists)
        }
        if !library.favoritesAlbums.isEmpty {
            await writeCached(cache: cache, key: Self.favoritesAlbumsMetadataKey, value: library.favoritesAlbums)
        }
        if !library.favoritesSongs.isEmpty {
            await writeCached(cache: cache, key: Self.favoritesSongsMetadataKey, value: library.favoritesSongs)
        }
    }

    func warmupLibrary() async {
        guard client != nil, !isOfflineSession else { return }
        let epoch = activeSessionEpoch

        await restoreLibraryFromDiskCache()
        guard !Task.isCancelled, activeSessionEpoch == epoch else { return }

        let isConstrained = NetworkMonitor.shared.isConstrained || NetworkMonitor.shared.isExpensive

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await self.migrateLegacyLocalSmartPlaylists()
                await self.refreshPlaylists()
                if !isConstrained {
                    await self.syncPlaylistsForOfflineCacheIfNeeded()
                }
            }
            group.addTask { await self.warmupRecentAlbums(epoch: epoch) }

            if !isConstrained {
                group.addTask { await self.warmupAlbums(epoch: epoch) }
                group.addTask { await self.warmupArtists(epoch: epoch) }
                group.addTask { await self.warmupGenres(epoch: epoch) }
                group.addTask { await self.syncStarredForOfflineCacheIfNeeded() }
            }
        }
    }

    private func warmupRecentAlbums(epoch: UUID) async {
        guard let client, !isOfflineSession, activeSessionEpoch == epoch else { return }
        if let fresh = try? await client.getAlbumList2(type: .newest, size: 48, offset: 0), !fresh.isEmpty {
            guard !Task.isCancelled, activeSessionEpoch == epoch else { return }
            library.recentAlbums = fresh
            library.recentAlbumsLoaded = true
            library.recentAllLoaded = fresh.count < 48
            await persistRecentAlbumsToDisk()
        }
    }

    private func warmupAlbums(epoch: UUID) async {
        guard let client, !isOfflineSession, activeSessionEpoch == epoch else { return }
        if let fresh = try? await client.getAlbumList2(type: .alphabeticalByName, size: 48, offset: 0), !fresh.isEmpty {
            guard !Task.isCancelled, activeSessionEpoch == epoch else { return }
            library.albums = fresh
            library.albumsLoaded = true
            library.albumsAllLoaded = fresh.count < 48
            await persistAlbumsToDisk()
        }
    }

    private func warmupArtists(epoch: UUID) async {
        guard let client, !isOfflineSession, activeSessionEpoch == epoch else { return }
        if let fresh = try? await client.getArtists(), !fresh.isEmpty {
            guard !Task.isCancelled, activeSessionEpoch == epoch else { return }
            library.artistIndexes = fresh
            library.artistIndexesLoaded = true
            await persistArtistsToDisk()
        }
    }

    private func warmupGenres(epoch: UUID) async {
        guard let client, !isOfflineSession, activeSessionEpoch == epoch else { return }
        if let fresh = try? await client.getGenres(), !fresh.isEmpty {
            guard !Task.isCancelled, activeSessionEpoch == epoch else { return }
            availableGenres = fresh
            await persistGenresToDisk()
        }
    }

    private static func albumDetailMetadataKey(for albumID: String) -> String { "detail_album_\(albumID)" }
    private static func playlistDetailMetadataKey(for playlistID: String) -> String { "detail_playlist_\(playlistID)" }
    private static func artistDetailMetadataKey(for artistID: String) -> String { "detail_artist_\(artistID)" }

    func cachedAlbumDetail(for albumID: String) async -> AlbumDetail? {
        if let memory = library.albumDetails[albumID] {
            library.recordAlbumDetailAccess(albumID)
            return memory
        }
        let epoch = activeSessionEpoch
        guard let cache,
              let detail: AlbumDetail = await readCached(cache: cache, key: Self.albumDetailMetadataKey(for: albumID)),
              activeSessionEpoch == epoch else {
            return nil
        }
        library.albumDetails[albumID] = detail
        library.recordAlbumDetailAccess(albumID)
        return detail
    }

    func persistAlbumDetail(_ detail: AlbumDetail) async {
        library.albumDetails[detail.id] = detail
        library.recordAlbumDetailAccess(detail.id)
        guard let cache else { return }
        await writeCached(cache: cache, key: Self.albumDetailMetadataKey(for: detail.id), value: detail)
    }

    func cachedPlaylistDetailFromDisk(for playlistID: String) async -> PlaylistDetail? {
        guard let cache else { return nil }
        return await readCached(cache: cache, key: Self.playlistDetailMetadataKey(for: playlistID))
    }

    func persistPlaylistDetailToDisk(_ detail: PlaylistDetail) async {
        guard let cache else { return }
        await writeCached(cache: cache, key: Self.playlistDetailMetadataKey(for: detail.id), value: detail)
    }

    func cachedArtistDetail(for artistID: String) async -> ArtistDetail? {
        if let memory = library.artistDetails[artistID] {
            library.recordArtistDetailAccess(artistID)
            return memory
        }
        let epoch = activeSessionEpoch
        guard let cache,
              let detail: ArtistDetail = await readCached(cache: cache, key: Self.artistDetailMetadataKey(for: artistID)),
              activeSessionEpoch == epoch else {
            return nil
        }
        library.artistDetails[artistID] = detail
        library.recordArtistDetailAccess(artistID)
        return detail
    }

    func persistArtistDetail(_ detail: ArtistDetail) async {
        library.artistDetails[detail.id] = detail
        library.recordArtistDetailAccess(detail.id)
        guard let cache else { return }
        await writeCached(cache: cache, key: Self.artistDetailMetadataKey(for: detail.id), value: detail)
    }
}
