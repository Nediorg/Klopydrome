import Foundation
import NavidromeClient

extension AppState {
    func isPlaylistDownloading(_ playlistID: String) -> Bool {
        activeDownloadTasks.contains { task in
            if case .playlist(let playlist) = task.kind {
                return playlist.id == playlistID
            }
            return false
        }
    }

    func cancelPlaylistDownload(_ playlistID: String) {
        let matching = activeDownloadTasks.filter { task in
            if case .playlist(let playlist) = task.kind {
                return playlist.id == playlistID
            }
            return false
        }
        for task in matching {
            cancelDownloadTask(task)
        }
    }

    func isAlbumDownloading(_ albumID: String) -> Bool {
        activeDownloadTasks.contains { task in
            if case .album(let album) = task.kind {
                return album.id == albumID
            }
            return false
        }
    }

    func cancelAlbumDownload(_ albumID: String) {
        let matching = activeDownloadTasks.filter { task in
            if case .album(let album) = task.kind {
                return album.id == albumID
            }
            return false
        }
        for task in matching {
            cancelDownloadTask(task)
        }
    }

    func cancelSongDownload(_ song: SubsonicSong) {
        cancelDownload(song)
        downloadProgress.removeValue(forKey: song.id)
        for task in activeDownloadTasks {
            cancelDownloadSongInTask(taskID: task.id, song: song)
        }
        unregisterDownload(from: [song])
    }

    func cacheArtist(_ artist: Artist) {
        guard client != nil else { return }
        Task {
            await enqueueArtistsForCaching([artist])
        }
    }

    func cacheAllStarredSongs() {
        guard let client else { return }
        Task {
            guard let result = try? await client.getStarred2() else { return }
            await MainActor.run {
                self.library.favoritesSongs = result.songs
                self.library.favoritesLoaded = true
                guard !result.songs.isEmpty else { return }
                self.cacheSongs(result.songs, title: "Favorite tracks".localized)
            }
        }
    }

    func cacheAllStarredAlbums() {
        guard let client else { return }
        Task {
            guard let result = try? await client.getStarred2() else { return }
            self.library.favoritesAlbums = result.albums
            self.library.favoritesLoaded = true
            await self.enqueueAlbumsForCaching(result.albums)
        }
    }

    func cacheAllStarredArtists() {
        guard let client else { return }
        Task {
            guard let result = try? await client.getStarred2() else { return }
            self.library.favoritesArtists = result.artists
            self.library.favoritesLoaded = true
            await self.enqueueArtistsForCaching(result.artists)
        }
    }

    func autoCacheStarredItemIfNeeded<T: Starable>(_ item: T) {
        guard serverConfig.cacheEnabled else { return }
        if serverConfig.effectiveCacheStarredSongs, let song = item as? SubsonicSong {
            cacheSong(song)
        } else if serverConfig.effectiveCacheStarredAlbums, let album = item as? SubsonicAlbum {
            cacheAlbum(album)
        } else if serverConfig.effectiveCacheStarredArtists, let artist = item as? Artist {
            cacheArtist(artist)
        }
    }

    func syncStarredForOfflineCacheIfNeeded() async {
        let hasFavoritesCaching = serverConfig.effectiveCacheStarredSongs ||
            serverConfig.effectiveCacheStarredAlbums ||
            serverConfig.effectiveCacheStarredArtists
        guard serverConfig.cacheEnabled,
              hasFavoritesCaching,
              let client, !isOfflineSession else { return }

        guard let result = try? await client.getStarred2() else { return }
        library.favoritesArtists = result.artists
        library.favoritesAlbums = result.albums
        library.favoritesSongs = result.songs
        library.favoritesLoaded = true

        if serverConfig.effectiveCacheStarredSongs, !result.songs.isEmpty {
            cacheSongs(result.songs, title: "Favorite tracks".localized)
        }
        if serverConfig.effectiveCacheStarredAlbums, !result.albums.isEmpty {
            await enqueueAlbumsForCaching(result.albums)
        }
        if serverConfig.effectiveCacheStarredArtists, !result.artists.isEmpty {
            await enqueueArtistsForCaching(result.artists)
        }
    }

    private func enqueueAlbumsForCaching(_ albums: [SubsonicAlbum], maxConcurrency: Int = 4) async {
        guard let client, !albums.isEmpty else { return }
        let epoch = activeSessionEpoch
        var iterator = albums.makeIterator()
        await withTaskGroup(of: (SubsonicAlbum, [SubsonicSong])?.self) { group in
            for _ in 0..<maxConcurrency {
                guard let album = iterator.next() else { break }
                group.addTask {
                    guard let songs = (try? await client.getAlbum(id: album.id))?.song,
                          !songs.isEmpty else { return nil }
                    return (album, songs)
                }
            }
            for await fetched in group {
                if let (album, songs) = fetched, !Task.isCancelled, activeSessionEpoch == epoch {
                    startDownloadTask(
                        kind: .album(album: album),
                        coverArt: album.coverArt ?? songs.first?.coverArt,
                        songs: songs
                    )
                }
                if !Task.isCancelled, activeSessionEpoch == epoch, let next = iterator.next() {
                    group.addTask {
                        guard let songs = (try? await client.getAlbum(id: next.id))?.song,
                              !songs.isEmpty else { return nil }
                        return (next, songs)
                    }
                }
            }
        }
    }

    private func enqueueArtistsForCaching(_ artists: [Artist], maxConcurrency: Int = 4) async {
        guard let client, !artists.isEmpty else { return }
        let epoch = activeSessionEpoch
        var iterator = artists.makeIterator()
        var albumsToCache: [SubsonicAlbum] = []
        var seenAlbumIDs: Set<String> = []
        await withTaskGroup(of: [SubsonicAlbum]?.self) { group in
            for _ in 0..<maxConcurrency {
                guard let artist = iterator.next() else { break }
                group.addTask {
                    (try? await client.getArtist(id: artist.id))?.album
                }
            }
            for await fetched in group {
                if let albums = fetched {
                    for album in albums where seenAlbumIDs.insert(album.id).inserted {
                        albumsToCache.append(album)
                    }
                }
                if !Task.isCancelled, activeSessionEpoch == epoch, let next = iterator.next() {
                    group.addTask {
                        (try? await client.getArtist(id: next.id))?.album
                    }
                }
            }
        }
        guard !Task.isCancelled, activeSessionEpoch == epoch else { return }
        await enqueueAlbumsForCaching(albumsToCache, maxConcurrency: maxConcurrency)
    }
}
