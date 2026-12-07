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
        let epoch = activeSessionEpoch
        Task {
            guard let result = try? await client.getStarred2(), activeSessionEpoch == epoch else { return }
            replaceFavorites(songs: result.songs)
            guard !result.songs.isEmpty else { return }
            cacheSongs(result.songs, title: "Favorite tracks".localized)
        }
    }

    func cacheAllStarredAlbums() {
        guard let client else { return }
        let epoch = activeSessionEpoch
        Task {
            guard let result = try? await client.getStarred2(), activeSessionEpoch == epoch else { return }
            replaceFavorites(albums: result.albums)
            await enqueueAlbumsForCaching(result.albums)
        }
    }

    func cacheAllStarredArtists() {
        guard let client else { return }
        let epoch = activeSessionEpoch
        Task {
            guard let result = try? await client.getStarred2(), activeSessionEpoch == epoch else { return }
            library.favoritesArtists = result.artists
            library.favoritesLoaded = true
            await enqueueArtistsForCaching(result.artists)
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

        let epoch = activeSessionEpoch
        guard let result = try? await client.getStarred2(), activeSessionEpoch == epoch else { return }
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
        guard activeSessionEpoch == epoch else { return }
        if serverConfig.effectiveCacheStarredArtists, !result.artists.isEmpty {
            await enqueueArtistsForCaching(result.artists)
        }
    }

    func cacheAllPlaylists() {
        guard let client, !followedPlaylistIDs.isEmpty else { return }
        let targetIDs = followedPlaylistIDs
        let epoch = activeSessionEpoch
        Task {
            guard let playlists = try? await client.getPlaylists(), activeSessionEpoch == epoch else { return }
            let followed = playlists.filter { targetIDs.contains($0.id) }
            await enqueuePlaylistsForCaching(followed)
        }
    }

    func syncPlaylistsForOfflineCacheIfNeeded() async {
        guard serverConfig.cacheEnabled,
              serverConfig.effectiveCachePlaylists,
              !followedPlaylistIDs.isEmpty,
              let client, !isOfflineSession else { return }
        let epoch = activeSessionEpoch
        let playlists = library.playlists.isEmpty
            ? ((try? await client.getPlaylists()) ?? [])
            : library.playlists
        guard activeSessionEpoch == epoch else { return }
        let followed = playlists.filter { followedPlaylistIDs.contains($0.id) }
        guard !followed.isEmpty else { return }
        await enqueuePlaylistsForCaching(followed)
    }

    private func enqueuePlaylistsForCaching(_ playlists: [PlaylistSummary], maxConcurrency: Int = 4) async {
        guard let client, !playlists.isEmpty else { return }
        let epoch = activeSessionEpoch
        var iterator = playlists.makeIterator()
        await withTaskGroup(of: (PlaylistSummary, PlaylistDetail)?.self) { group in
            for _ in 0..<maxConcurrency {
                guard let playlist = iterator.next() else { break }
                group.addTask {
                    guard let detail = try? await client.getPlaylist(id: playlist.id) else { return nil }
                    return (playlist, detail)
                }
            }
            for await fetched in group {
                if let (playlist, detail) = fetched, !Task.isCancelled, activeSessionEpoch == epoch {
                    try? await offlineRepository?.savePlaylistDetail(detail)
                    let songs = detail.entry ?? []
                    if !songs.isEmpty, !isPlaylistDownloading(playlist.id) {
                        startDownloadTask(
                            kind: .playlist(playlist: playlist),
                            coverArt: playlist.coverArt ?? songs.first?.coverArt,
                            songs: songs
                        )
                    }
                }
                if !Task.isCancelled, activeSessionEpoch == epoch, let next = iterator.next() {
                    group.addTask {
                        guard let detail = try? await client.getPlaylist(id: next.id) else { return nil }
                        return (next, detail)
                    }
                }
            }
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
