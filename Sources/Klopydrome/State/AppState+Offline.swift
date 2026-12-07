import AppKit
import Foundation
import NavidromeClient

extension AppState {
    enum PendingMutationsChoice { case apply, discard }
    enum PendingMutationsContext { case previousSession, offlineDisabled }

    @MainActor
    func confirmOfflineAction() -> Bool {
        guard isOfflineSession else { return true }
        guard !serverConfig.effectiveSuppressOfflineActionWarning else { return true }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert.makeSuppressible(
            message: "Server Offline".localized,
            informativeText: "After reconnecting, some changes may not be applied. Continue anyway?".localized,
            buttons: ["Continue".localized, "Cancel".localized],
            style: .warning
        )

        let response = alert.runModal()
        if alert.suppressionButton?.state == .on {
            serverConfig.effectiveSuppressOfflineActionWarning = true
            persist()
        }
        return response == .alertFirstButtonReturn
    }

    func pendingActionsSummary(for mutations: OfflineMutations) -> [String] {
        var summary: [String] = []
        if !mutations.playlists.isEmpty { summary.append("Playlist changes or additions".localized) }
        if !mutations.stars.isEmpty { summary.append("Favorites".localized) }
        if !mutations.ratings.isEmpty { summary.append("Track ratings".localized) }
        return summary
    }

    @MainActor
    func promptPendingMutationsConfirmation(
        mutations: OfflineMutations,
        context: PendingMutationsContext? = nil
    ) -> PendingMutationsChoice {
        NSApp.activate(ignoringOtherApps: true)
        let actions = pendingActionsSummary(for: mutations)
        let bulletList = actions.map { "• \($0)" }.joined(separator: "\n")
        let effectiveContext = context ?? (isLaunching ? .previousSession : .offlineDisabled)
        let intro: String
        switch effectiveContext {
        case .previousSession:
            intro = "Local changes from the previous session were not synced:".localized
        case .offlineDisabled:
            intro = "Local changes accumulated while offline:".localized
        }
        let question = "Apply them to the server?".localized
        let alert = NSAlert.makeSuppressible(
            message: "Local Changes".localized,
            informativeText: "\(intro)\n\n\(bulletList)\n\n\(question)",
            buttons: ["Apply".localized, "Don't Apply".localized]
        )

        let response = alert.runModal()
        if alert.suppressionButton?.state == .on {
            serverConfig.effectiveSuppressOfflinePrompts = true
            persist()
        }

        switch response {
        case .alertFirstButtonReturn:
            return .apply
        default:
            return .discard
        }
    }

    func setupOfflineRepository(host: String) async {
        if offlineRepository != nil && currentOfflineHost == host {
            return
        }
        let epoch = activeSessionEpoch
        if let inflight = setupOfflineRepositoryTask,
           inflight.host == host,
           inflight.epoch == epoch {
            await inflight.task.value
            return
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.setupOfflineRepositoryTask?.host == host,
                   self.setupOfflineRepositoryTask?.epoch == epoch {
                    self.setupOfflineRepositoryTask = nil
                }
            }
            let repository: SwiftDataOfflineRepository?
            let isPersistent: Bool
            if let onDisk = try? await SwiftDataOfflineRepository.makeDefaultAsync(serverHost: host) {
                repository = onDisk
                isPersistent = true
            } else {
                repository = try? await SwiftDataOfflineRepository.makeInMemoryAsync()
                isPersistent = false
            }
            guard epoch == self.activeSessionEpoch, let repository else { return }
            self.offlineRepository = repository
            self.currentOfflineHost = isPersistent ? host : nil
            let expectedMutationURL = SwiftDataOfflineRepository.storeURL(forServer: host)
                .deletingLastPathComponent()
                .appendingPathComponent("offline_mutations.json")
            if self.offlineMutationStore?.fileURL != expectedMutationURL {
                self.offlineMutationStore = OfflineMutationStore(serverHost: host)
            }
            let cacheRoot = CacheManager.root(forServer: host)
            await OfflineMigration.migrateIfNeeded(cacheRoot: cacheRoot, repository: repository)
        }
        setupOfflineRepositoryTask = (host, epoch, task)
        await task.value
    }

    func restoreOfflineCatalog() async {
        guard let offlineRepository else { return }
        if !cachedStreamKeysSeeded {
            await seedCachedStreamKeys()
        }
        let tracks = (try? await offlineRepository.fetchDownloadedTracks()) ?? []
        let songs = tracks.filter { isCached($0) }
        replaceDownloadedSongs(songs)
        await syncProtectedCacheKeys()
    }

    func syncProtectedCacheKeys() async {
        guard let cache else { return }
        let keys = Set(downloadedSongs.flatMap { song in
            candidateSuffixes(for: song).map { CacheManager.streamKey(songId: song.id, suffix: $0) }
        })
        await cache.setProtectedKeys(keys)
    }

    var effectiveUsername: String {
        if let username = client?.config.username, !username.isEmpty {
            return username
        }
        return serverConfig.username
    }

    func restoreOfflineLibrary() async {
        let epoch = activeSessionEpoch
        await restoreOfflineCatalog()
        guard activeSessionEpoch == epoch, let offlineRepository else { return }
        let songs = downloadedSongs
        let downloadedAlbumIDs = Set(songs.compactMap { $0.albumId ?? $0.parent })
        let savedAlbums = (try? await offlineRepository.fetchAlbums()) ?? []
        guard activeSessionEpoch == epoch else { return }
        let matchingSavedAlbums = savedAlbums.filter { downloadedAlbumIDs.contains($0.id) }
        let fallbackAlbums = offlineAlbums(from: songs)
        let matchingIDs = Set(matchingSavedAlbums.map(\.id))
        let missingAlbums = fallbackAlbums.filter { !matchingIDs.contains($0.id) }
        let albums = (matchingSavedAlbums + missingAlbums).sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }

        let downloadedTrackIDs = Set(songs.map(\.id))
        let playlists = (try? await offlineRepository.fetchPlaylists(
            matchingDownloadedTrackIDs: downloadedTrackIDs
        )) ?? []
        guard activeSessionEpoch == epoch else { return }

        library.songs = songs
        library.songsLoaded = true
        library.albums = albums
        library.albumsLoaded = true
        library.albumsAllLoaded = true
        library.recentAlbums = albums
        library.recentAlbumsLoaded = true
        library.recentAllLoaded = true
        replaceFavorites(songs: songs.filter { isStarred($0) })
        library.playlists = playlists
        library.playlistsLoaded = true
        library.artistIndexes = offlineArtistIndexes(from: songs)
        library.artistIndexesLoaded = true
        library.homeShelves = [:]
        library.homeShelvesLoaded = true
        await restorePendingOfflineMutations()
    }

    func persistOfflineSong(_ song: SubsonicSong) async {
        guard let offlineRepository else { return }
        try? await offlineRepository.saveTrack(song)
    }

    func removeOfflineSong(_ song: SubsonicSong) async {
        guard let offlineRepository else { return }
        try? await offlineRepository.removeTrack(id: song.id)
    }

    func clearOfflineCatalog() async {
        guard let offlineRepository else { return }
        try? await offlineRepository.clearAll()
    }

    func persistOfflinePlaylists(_ playlists: [PlaylistSummary]) async {
        guard let offlineRepository else { return }
        try? await offlineRepository.savePlaylists(playlists)
    }

    func persistOfflineAlbumDetail(_ detail: AlbumDetail) async {
        guard let offlineRepository else { return }
        try? await offlineRepository.saveAlbumDetail(detail)
    }

    func offlineAlbumDetail(for albumID: String) async -> AlbumDetail? {
        if let offlineRepository,
           let detail = try? await offlineRepository.fetchAlbumDetail(id: albumID) {
            let hasAnyDownloaded = detail.song?.contains(where: { isCached($0) }) ?? false
            if hasAnyDownloaded {
                return detail
            }
        }

        let fallbackSongs = downloadedSongs.filter { ($0.albumId ?? $0.parent) == albumID }
        guard let first = fallbackSongs.first else { return nil }
        return AlbumDetail(
            id: albumID,
            name: first.album,
            artist: first.albumArtist ?? first.artist,
            artistId: first.artistId,
            coverArt: first.coverArt,
            songCount: fallbackSongs.count,
            duration: fallbackSongs.reduce(0) { $0 + ($1.duration ?? 0) },
            year: first.year,
            genre: first.genre,
            song: fallbackSongs
        )
    }

    func offlinePlaylistDetail(for playlistID: String) async -> PlaylistDetail? {
        guard let offlineRepository,
              let detail = try? await offlineRepository.fetchPlaylistDetail(id: playlistID) else {
            return nil
        }
        let hasAnyDownloaded = detail.entry?.contains(where: { isCached($0) }) ?? false
        guard hasAnyDownloaded else { return nil }
        return detail
    }

    func hydrateOfflineStoreIfNeeded(preserveExistingLibrary: Bool) async {
        guard !serverConfig.url.isEmpty else { return }
        let epoch = activeSessionEpoch
        let storageKey = effectiveStorageKey
        let offlineCache = cache ?? CacheManager(rootURL: CacheManager.root(forServer: storageKey))
        if cache == nil {
            cache = offlineCache
            attachCacheEvictionHook(to: offlineCache)
            resetCacheState()
        }
        if !cachedStreamKeysSeeded {
            await seedCachedStreamKeys()
            guard activeSessionEpoch == epoch else { return }
        }
        await setupOfflineRepository(host: storageKey)
        guard activeSessionEpoch == epoch else { return }
        await restoreHydratedLibrary(preserveExistingLibrary: preserveExistingLibrary, epoch: epoch)
        guard activeSessionEpoch == epoch else { return }
        await applyCacheLimits()
    }

    private func restoreHydratedLibrary(preserveExistingLibrary: Bool, epoch: UUID) async {
        if preserveExistingLibrary {
            await restoreOfflineCatalog()
            guard activeSessionEpoch == epoch else { return }
            await restorePendingOfflineMutations()
            return
        }
        await restoreLibraryFromDiskCache()
        guard activeSessionEpoch == epoch else { return }
        let hasCachedHome = !library.homeShelves.isEmpty || !library.albums.isEmpty
        if hasCachedHome {
            await restoreOfflineCatalog()
            guard activeSessionEpoch == epoch else { return }
            await restorePendingOfflineMutations()
        } else {
            await restoreOfflineLibrary()
        }
    }

    func enterManualOfflineMode() async {
        guard !serverConfig.url.isEmpty else {
            updateConnectionState(.unconfigured)
            return
        }
        let epoch = advanceSessionEpoch()
        suspendSessionTasks(stopReconnect: true, clearPlaylistStates: false)
        pauseDownloadWorkerForOffline()

        client = nil
        navidrome = nil
        updateConnectionState(.manualOffline)

        let storageKey = effectiveStorageKey
        let offlineCache = CacheManager(rootURL: CacheManager.root(forServer: storageKey))
        cache = offlineCache
        attachCacheEvictionHook(to: offlineCache)
        resetCacheState()
        await seedCachedStreamKeys()
        guard activeSessionEpoch == epoch else { return }
        await setupOfflineRepository(host: storageKey)
        guard activeSessionEpoch == epoch else { return }
        await restoreOfflineLibrary()
        guard activeSessionEpoch == epoch else { return }
        await applyCacheLimits()
        guard activeSessionEpoch == epoch else { return }
        configureCoverArt(client: nil, cache: offlineCache)
    }

    func offlineArtists(from songs: [SubsonicSong]) -> [Artist] {
        var artistsByID: [String: Artist] = [:]
        var albumIDsByArtist: [String: Set<String>] = [:]

        for song in songs {
            guard let artistName = extractSongArtistName(song) else { continue }
            let artistID = song.artistId ?? song.albumArtistId ?? artistName
            if let albumID = song.albumId ?? song.parent {
                albumIDsByArtist[artistID, default: []].insert(albumID)
            }
            if artistsByID[artistID] == nil {
                artistsByID[artistID] = Artist(id: artistID, name: artistName, albumCount: 1, artistImageUrl: nil)
            }
        }

        for album in library.albums {
            guard let albumArtist = album.artist?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !albumArtist.isEmpty else { continue }
            let artistID = album.artistId ?? albumArtist
            albumIDsByArtist[artistID, default: []].insert(album.id)
            if artistsByID[artistID] == nil {
                artistsByID[artistID] = Artist(id: artistID, name: albumArtist, albumCount: 1, artistImageUrl: nil)
            }
        }

        return artistsByID.values.map { artist in
            let count = albumIDsByArtist[artist.id]?.count ?? 1
            return Artist(id: artist.id, name: artist.name, albumCount: count, artistImageUrl: artist.artistImageUrl)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func extractSongArtistName(_ song: SubsonicSong) -> String? {
        if let trimmedArtist = song.artist?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedArtist.isEmpty {
            return trimmedArtist
        }
        if let trimmedAlbumArtist = song.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedAlbumArtist.isEmpty {
            return trimmedAlbumArtist
        }
        if song.effectiveAlbumArtist != "Unknown Artist" {
            return song.effectiveAlbumArtist
        }
        return nil
    }

    func offlineArtistIndexes(from songs: [SubsonicSong]) -> [ArtistIndex] {
        let allArtists = offlineArtists(from: songs)
        let grouped = Dictionary(grouping: allArtists) { artist -> String in
            let first = artist.name.prefix(1).uppercased()
            return first.isEmpty ? "#" : first
        }
        let sortedKeys = grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return sortedKeys.map { key in
            ArtistIndex(name: key, artist: grouped[key])
        }
    }

    func artistCoverArtLookup() -> (byID: [String: String], byName: [String: String]) {
        let key = ArtistCoverLookupKey(
            downloadedCount: downloadedSongs.count,
            firstDownloadedID: downloadedSongs.first?.id,
            lastDownloadedID: downloadedSongs.last?.id,
            albumsCount: library.albums.count,
            firstAlbumID: library.albums.first?.id,
            lastAlbumID: library.albums.last?.id
        )
        if let cached = cachedArtistCoverLookup, cached.key == key {
            return (cached.byID, cached.byName)
        }
        var byID: [String: String] = [:]
        var byName: [String: String] = [:]
        populateArtistCovers(from: downloadedSongs, byID: &byID, byName: &byName)
        populateArtistCovers(from: library.albums, byID: &byID, byName: &byName)
        cachedArtistCoverLookup = (key, byID, byName)
        return (byID, byName)
    }

    private func populateArtistCovers(
        from songs: [SubsonicSong],
        byID: inout [String: String],
        byName: inout [String: String]
    ) {
        for song in songs {
            guard let cover = song.coverArt, !cover.isEmpty else { continue }
            if let id = song.artistId, byID[id] == nil { byID[id] = cover }
            if let id = song.albumArtistId, byID[id] == nil { byID[id] = cover }
            if let name = song.artist?.lowercased(), !name.isEmpty, byName[name] == nil { byName[name] = cover }
            if let name = song.albumArtist?.lowercased(), !name.isEmpty, byName[name] == nil { byName[name] = cover }
        }
    }

    private func populateArtistCovers(
        from albums: [SubsonicAlbum],
        byID: inout [String: String],
        byName: inout [String: String]
    ) {
        for album in albums {
            guard let cover = album.coverArt, !cover.isEmpty else { continue }
            if let id = album.artistId, byID[id] == nil { byID[id] = cover }
            if let name = album.artist?.lowercased(), !name.isEmpty, byName[name] == nil { byName[name] = cover }
        }
    }

    func coverArtForArtist(_ artist: Artist) -> String? {
        let lookup = artistCoverArtLookup()
        if let cover = lookup.byID[artist.id] {
            return cover
        }
        let lowerName = artist.name.lowercased()
        if !lowerName.isEmpty, let cover = lookup.byName[lowerName] {
            return cover
        }
        return nil
    }

    func offlineAlbums(from songs: [SubsonicSong]) -> [SubsonicAlbum] {
        let grouped = Dictionary(grouping: songs, by: { $0.albumId ?? $0.parent ?? $0.album ?? $0.id })
        return grouped.compactMap { albumIdentifier, tracks in
            guard let first = tracks.first else { return nil }
            return SubsonicAlbum(
                id: albumIdentifier,
                title: first.album,
                album: first.album,
                name: first.album,
                artist: first.albumArtist ?? first.artist,
                artistId: first.artistId,
                coverArt: first.coverArt,
                songCount: tracks.count,
                duration: tracks.reduce(0) { $0 + ($1.duration ?? 0) },
                year: first.year,
                genre: first.genre
            )
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    func offlineGenres(from songs: [SubsonicSong]) -> [Genre] {
        var counts: [String: Int] = [:]
        for song in songs {
            guard let rawGenre = song.genre?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawGenre.isEmpty else {
                continue
            }
            counts[rawGenre, default: 0] += 1
        }
        return counts.map { name, count in
            Genre(value: name, songCount: count, albumCount: nil)
        }
    }
}
