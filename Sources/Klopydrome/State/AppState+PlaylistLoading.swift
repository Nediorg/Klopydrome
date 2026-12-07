import Foundation
import NavidromeClient

extension AppState {
    func cachedPlaylistDetail(for playlist: PlaylistSummary) -> PlaylistDetail? {
        guard !playlist.isSmart else { return nil }
        guard let detail = library.playlistDetails[playlist.id],
              detail.changed == playlist.changed,
              detail.songCount == playlist.songCount else {
            return nil
        }
        let cachedSongs = detail.entry ?? []
        let expectedCount = playlist.songCount ?? 0
        guard expectedCount == 0 || !cachedSongs.isEmpty else {
            return nil
        }
        return detail
    }

    func cachePlaylistDetail(_ detail: PlaylistDetail) {
        library.playlistDetails[detail.id] = detail
        library.recordPlaylistDetailAccess(detail.id)
    }

    func invalidatePlaylistDetail(for playlistID: String) {
        cancelPlaylistLoad(for: playlistID)
        library.playlistDetails[playlistID] = nil
        let targetCache = cache
        Task {
            await targetCache?.removeFile(for: .metadata, key: "detail_playlist_\(playlistID)")
        }
    }

    func playlistLoadState(for playlist: PlaylistSummary) -> PlaylistLoadState? {
        playlistLoadStates[playlist.id]
    }

    func loadPlaylistIfNeeded(_ playlist: PlaylistSummary, forceReload: Bool = false) {
        recordPlaylistAccess(playlist.id)
        let existing = playlistLoadStates[playlist.id]
        if forceReload {
            playlistLoadTasks[playlist.id]?.cancel()
            playlistLoadTasks[playlist.id] = nil
            playlistLoadTokens[playlist.id] = nil
        } else if let task = playlistLoadTasks[playlist.id], !task.isCancelled {
            return
        } else if let state = existing, state.matches(playlist) {
            return
        }

        let hasNoSongs = existing?.songs.isEmpty ?? true
        if hasNoSongs, !forceReload, let cached = cachedPlaylistDetail(for: playlist) {
            installCompletedPlaylist(cached, for: playlist)
            return
        }

        if isOfflineSession {
            loadOfflinePlaylistSession(for: playlist, existing: existing)
            return
        }

        guard let client else {
            if isConnecting {
                var state = playlistLoadStates[playlist.id] ?? PlaylistLoadState(summary: playlist, existing: existing)
                if state.songs.isEmpty {
                    state.phase = .loading
                    playlistLoadStates[playlist.id] = state
                }
            } else if playlistLoadStates[playlist.id] == nil {
                playlistLoadStates[playlist.id] = PlaylistLoadState(summary: playlist, existing: existing)
            }
            return
        }

        let id = playlist.id
        let token = UUID()
        playlistLoadTokens[id] = token

        let hasLoadedSongs = !(playlistLoadStates[id]?.songs.isEmpty ?? true)
        var state = playlistLoadStates[id] ?? PlaylistLoadState(summary: playlist, existing: existing)
        state.phase = hasLoadedSongs ? .syncing : .loading
        playlistLoadStates[id] = state

        playlistLoadTasks[id] = Task { [weak self, client] in
            await self?.streamPlaylist(playlist, client: client, token: token, forceReload: forceReload)
        }
    }

    private func loadOfflinePlaylistSession(for playlist: PlaylistSummary, existing: PlaylistLoadState?) {
        let id = playlist.id
        let token = UUID()
        let epoch = activeSessionEpoch
        playlistLoadTokens[id] = token
        if existing?.songs.isEmpty ?? true {
            var state = existing ?? PlaylistLoadState(summary: playlist)
            state.phase = .loading
            playlistLoadStates[id] = state
        }
        playlistLoadTasks[id] = Task { [weak self] in
            guard let self else { return }
            let cached = await self.offlinePlaylistDetail(for: id)
            await MainActor.run {
                guard self.activeSessionEpoch == epoch,
                      self.playlistLoadTokens[id] == token,
                      !Task.isCancelled else { return }
                if let cached {
                    self.installCompletedPlaylist(cached, for: playlist)
                } else {
                    var state = self.playlistLoadStates[id] ?? PlaylistLoadState(summary: playlist, existing: existing)
                    if state.songs.isEmpty {
                        state.phase = .idle
                        self.playlistLoadStates[id] = state
                    }
                }
                self.playlistLoadTasks[id] = nil
            }
        }
    }

    func reloadPlaylist(_ playlist: PlaylistSummary) async {
        loadPlaylistIfNeeded(playlist, forceReload: true)
        if let task = playlistLoadTasks[playlist.id] {
            await task.value
        }
    }

    func playlistSongs(for playlist: PlaylistSummary) async -> [SubsonicSong] {
        loadPlaylistIfNeeded(playlist)
        if let state = playlistLoadState(for: playlist), !state.songs.isEmpty {
            return state.songs
        }
        if let task = playlistLoadTasks[playlist.id] {
            await task.value
        }
        return playlistLoadState(for: playlist)?.songs ?? []
    }

    func play(_ playlist: PlaylistSummary) async {
        let songs = await playlistSongs(for: playlist)
        play(songs, at: 0, context: .playlist(playlist))
    }

    func playShuffled(_ playlist: PlaylistSummary) async {
        let songs = await playlistSongs(for: playlist)
        playShuffled(songs, context: .playlist(playlist))
    }

    func playNext(_ playlist: PlaylistSummary) async {
        let songs = await playlistSongs(for: playlist)
        playNext(songs)
    }

    func playLater(_ playlist: PlaylistSummary) async {
        let songs = await playlistSongs(for: playlist)
        playLater(songs)
    }

    func cancelPlaylistLoads(clearStates: Bool = true) {
        if clearStates {
            for task in playlistLoadTasks.values { task.cancel() }
            playlistLoadTasks = [:]
            playlistLoadTokens = [:]
            playlistLoadStates = [:]
            return
        }
        for id in Array(playlistLoadTasks.keys) {
            cancelPlaylistLoad(for: id, clearState: false)
        }
    }

    func cancelPlaylistLoad(for playlistID: String, clearState: Bool = true) {
        playlistLoadTasks[playlistID]?.cancel()
        playlistLoadTasks[playlistID] = nil
        playlistLoadTokens[playlistID] = nil
        if clearState {
            playlistLoadStates[playlistID] = nil
        } else if var state = playlistLoadStates[playlistID] {
            if state.phase == .loading && state.songs.isEmpty {
                playlistLoadStates[playlistID] = nil
            } else if state.phase == .syncing || state.phase == .loading {
                state.phase = .idle
                playlistLoadStates[playlistID] = state
            }
        }
    }

    func cancelPlaylistTask(for playlistID: String) {
        cancelPlaylistLoad(for: playlistID, clearState: false)
    }

    private func hydratePlaylistFromDiskCache(
        playlist: PlaylistSummary,
        id: String,
        token: UUID
    ) async -> Bool {
        guard let diskCached = await cachedPlaylistDetailFromDisk(for: id) else { return false }
        guard playlistLoadTokens[id] == token, !Task.isCancelled else { return false }

        let cachedSongs = diskCached.entry ?? []
        let expectedCount = playlist.songCount ?? 0
        let hasExpectedSongs = expectedCount == 0 || !cachedSongs.isEmpty
        if !playlist.isSmart,
           diskCached.changed == playlist.changed,
           diskCached.songCount == playlist.songCount,
           hasExpectedSongs {
            installCompletedPlaylist(diskCached, for: playlist)
            cachePlaylistDetail(diskCached)
            return true
        }

        var state = playlistLoadStates[id] ?? PlaylistLoadState(summary: playlist)
        if state.songs.isEmpty, !cachedSongs.isEmpty {
            state.detail = diskCached
            state.songs = cachedSongs
            state.phase = .syncing
            playlistLoadStates[id] = state
            cachePlaylistDetail(diskCached)
        }
        return false
    }

    private func streamPlaylist(
        _ playlist: PlaylistSummary,
        client: SubsonicClient,
        token: UUID,
        forceReload: Bool = false
    ) async {
        let id = playlist.id
        let epoch = activeSessionEpoch
        if !forceReload, await hydratePlaylistFromDiskCache(playlist: playlist, id: id, token: token) {
            guard activeSessionEpoch == epoch, playlistLoadTokens[id] == token else { return }
            playlistLoadTasks[id] = nil
            playlistLoadTokens[id] = nil
            return
        }

        do {
            try await streamPlaylistChunks(playlist, client: client, token: token, epoch: epoch)
        } catch {
            guard activeSessionEpoch == epoch, playlistLoadTokens[id] == token, !Task.isCancelled else { return }
            var state = playlistLoadStates[id] ?? PlaylistLoadState(summary: playlist)
            if state.songs.isEmpty, let offline = await offlinePlaylistDetail(for: id) {
                guard activeSessionEpoch == epoch, playlistLoadTokens[id] == token, !Task.isCancelled else { return }
                state.detail = offline
                state.songs = offline.entry ?? []
            }
            guard activeSessionEpoch == epoch, playlistLoadTokens[id] == token, !Task.isCancelled else { return }
            state.phase = state.songs.isEmpty ? .failed(error.localizedDescription) : .idle
            playlistLoadStates[id] = state
        }
        guard activeSessionEpoch == epoch, playlistLoadTokens[id] == token else { return }
        playlistLoadTasks[id] = nil
        playlistLoadTokens[id] = nil
    }

    private func streamPlaylistChunks(
        _ playlist: PlaylistSummary,
        client: SubsonicClient,
        token: UUID,
        epoch: UUID
    ) async throws {
        let id = playlist.id
        var didReceiveHeader = false
        var didReplaceStaleSongs = false
        for try await chunk in client.getPlaylistChunked(id: id) {
            guard playlistLoadTokens[id] == token, !Task.isCancelled else { return }
            var state = playlistLoadStates[id] ?? PlaylistLoadState(summary: playlist)
            switch chunk {
            case .header(let detail):
                didReceiveHeader = true
                state.detail = detail
            case .songs(let songs):
                if !didReplaceStaleSongs {
                    state.songs = songs
                    didReplaceStaleSongs = true
                } else {
                    state.songs.append(contentsOf: songs)
                }
            }
            playlistLoadStates[id] = state
        }
        guard playlistLoadTokens[id] == token, !Task.isCancelled else { return }
        guard didReceiveHeader || didReplaceStaleSongs else {
            throw URLError(.badServerResponse)
        }
        var state = playlistLoadStates[id] ?? PlaylistLoadState(summary: playlist)
        let songs = didReplaceStaleSongs ? state.songs : []
        let detail = playlistDetail(from: state.detail, playlist: playlist, songs: songs)
        let previousDetail = library.playlistDetails[id]
        let isUnchanged = previousDetail == detail

        state.detail = detail
        state.songs = songs
        state.phase = .complete
        playlistLoadStates[id] = state
        recordPlaylistAccess(id)

        guard !isUnchanged else { return }

        cachePlaylistDetail(detail)
        await persistPlaylistDetailToDisk(detail)
        guard activeSessionEpoch == epoch, playlistLoadTokens[id] == token, !Task.isCancelled else { return }
        let repo = offlineRepository
        Task.detached(priority: .utility) {
            try? await repo?.savePlaylistDetail(detail)
        }
        syncPlaylistSummaryWithDetail(detail)
    }

    func syncPlaylistSummaryWithDetail(_ detail: PlaylistDetail) {
        let id = detail.id
        let fresh = detail.summary
        if let idx = library.playlists.firstIndex(where: { $0.id == id }) {
            library.playlists[idx] = fresh
            if nav.selectedPlaylist?.id == id {
                nav.selectedPlaylist = fresh
            }
        }
        for (index, destination) in nav.history.enumerated() {
            if case .playlist(let summary) = destination, summary.id == id {
                nav.history[index] = .playlist(fresh)
            }
        }
        if case .playlist(let summary) = player.playbackContext, summary.id == id {
            player.playbackContext = .playlist(fresh)
        }
    }

    private func installCompletedPlaylist(_ detail: PlaylistDetail, for playlist: PlaylistSummary) {
        recordPlaylistAccess(playlist.id)
        var state = PlaylistLoadState(summary: playlist)
        state.detail = detail
        state.songs = detail.entry ?? []
        state.phase = .complete
        playlistLoadStates[playlist.id] = state
    }

    private func playlistDetail(
        from header: PlaylistDetail?,
        playlist: PlaylistSummary,
        songs: [SubsonicSong]
    ) -> PlaylistDetail {
        let source = header ?? PlaylistDetail(summary: playlist)
        return source.withEntries(songs, songCount: source.songCount)
    }

    func simulatePlaylistLoadError(for playlistID: String, message: String) {
        cancelPlaylistLoad(for: playlistID)
        if let summary = library.playlists.first(where: { $0.id == playlistID }) ?? nav.selectedPlaylist {
            var state = PlaylistLoadState(summary: summary)
            state.phase = .failed(message)
            state.songs = []
            playlistLoadStates[playlistID] = state
        }
    }
}
