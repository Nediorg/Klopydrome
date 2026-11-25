import Foundation
import NavidromeClient

extension AppState {
    func isPlaylistReadOnly(id playlistID: String) -> Bool {
        guard let target = library.playlists.first(where: { $0.id == playlistID }) else { return false }
        return target.isSmart || (target.isReadonly ?? false)
    }

    func addToPlaylist(_ songs: [SubsonicSong], playlistID: String) async {
        guard confirmOfflineAction(), !isPlaylistReadOnly(id: playlistID) else { return }
        if let client, allowsNetworkRequests {
            do {
                try await client.updatePlaylist(id: playlistID, addSongIds: songs.map(\.id))
                recordRecentPlaylist(playlistID)
                invalidatePlaylistDetail(for: playlistID)
                await refreshPlaylists()
                let isCurrent = nav.selectedPlaylist?.id == playlistID || nav.history.last?.playlistID == playlistID
                if let updated = library.playlists.first(where: { $0.id == playlistID }), isCurrent {
                    await reloadPlaylist(updated)
                }
            } catch where isTransientTransportError(error) {
                await applyOfflineAddToPlaylist(songs: songs, playlistID: playlistID)
            } catch {
                return
            }
        } else {
            await applyOfflineAddToPlaylist(songs: songs, playlistID: playlistID)
        }
    }

    private func applyOfflineAddToPlaylist(songs: [SubsonicSong], playlistID: String) async {
        queueOfflineAddToPlaylist(playlistID: playlistID, songIDs: songs.map(\.id))
        recordRecentPlaylist(playlistID)
        if let idx = library.playlists.firstIndex(where: { $0.id == playlistID }) {
            let p = library.playlists[idx]
            library.playlists[idx] = p.updating(
                songCount: (p.songCount ?? 0) + songs.count,
                duration: (p.duration ?? 0) + songs.reduce(0) { $0 + ($1.duration ?? 0) }
            )
        }
        var existingSongs = playlistLoadStates[playlistID]?.songs
        if existingSongs == nil, let offlineRepository {
            existingSongs = (try? await offlineRepository.fetchPlaylistDetail(id: playlistID))?.entry ?? []
        }
        var updatedSongs = existingSongs ?? []
        updatedSongs.append(contentsOf: songs)

        if var state = playlistLoadStates[playlistID] {
            state.songs = updatedSongs
            playlistLoadStates[playlistID] = state
        }
        if let offlineRepository {
            let totalDuration = updatedSongs.reduce(0) { $0 + ($1.duration ?? 0) }
            let base = playlistLoadStates[playlistID]?.detail
                ?? library.playlists.first(where: { $0.id == playlistID }).map { PlaylistDetail(summary: $0) }
                ?? PlaylistDetail(id: playlistID, name: "", isPublic: false)
            let detail = base.withEntries(updatedSongs, duration: totalDuration)
            try? await offlineRepository.savePlaylistDetail(detail)
        }
    }

    @discardableResult
    func createPlaylist(
        name: String,
        songs: [SubsonicSong],
        comment: String? = nil,
        isPublic: Bool = false
    ) async -> PlaylistDetail? {
        guard confirmOfflineAction() else { return nil }
        if let client, allowsNetworkRequests {
            do {
                let created = try await client.createPlaylist(name: name, songIds: songs.map(\.id))
                recordRecentPlaylist(created.id)
                if (comment != nil && !comment!.isEmpty) || isPublic {
                    try? await client.updatePlaylist(id: created.id, comment: comment, isPublic: isPublic)
                }
                await refreshPlaylists()
                return created
            } catch where isTransientTransportError(error) {
                await applyOfflineCreatePlaylist(name: name, songs: songs, comment: comment, isPublic: isPublic)
                return nil
            } catch {
                return nil
            }
        }
        await applyOfflineCreatePlaylist(name: name, songs: songs, comment: comment, isPublic: isPublic)
        return nil
    }

    private func applyOfflineCreatePlaylist(
        name: String,
        songs: [SubsonicSong],
        comment: String?,
        isPublic: Bool
    ) async {
        let tempID = "offline_\(UUID().uuidString)"
        queueOfflineCreatePlaylist(tempID: tempID, name: name, songIDs: songs.map(\.id), comment: comment, isPublic: isPublic)
        let localSummary = PlaylistSummary(
            id: tempID,
            name: name,
            comment: comment,
            songCount: songs.count,
            duration: songs.reduce(0) { $0 + ($1.duration ?? 0) },
            isPublic: isPublic
        )
        library.playlists.insert(localSummary, at: 0)
        recordRecentPlaylist(tempID)
        if let offlineRepository {
            let detail = PlaylistDetail(
                id: tempID,
                name: name,
                comment: comment,
                songCount: songs.count,
                duration: songs.reduce(0) { $0 + ($1.duration ?? 0) },
                isPublic: isPublic,
                entry: songs
            )
            try? await offlineRepository.savePlaylistDetail(detail)
        }
    }

    func recordRecentPlaylist(_ id: String) {
        var recent = recentPlaylistIDs
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recentPlaylistIDs = Array(recent.prefix(10))
    }

    func refreshPlaylists() async {
        guard let client else { return }
        let epoch = activeSessionEpoch
        guard let fresh = try? await client.getPlaylists() else { return }
        guard activeSessionEpoch == epoch else { return }
        let summariesByID = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0) })
        library.playlistDetails = library.playlistDetails.filter { id, detail in
            guard let summary = summariesByID[id] else { return false }
            return detail.changed == summary.changed && detail.songCount == summary.songCount
        }
        library.playlists = fresh
        library.playlistsLoaded = true
        await persistOfflinePlaylists(fresh)
        guard activeSessionEpoch == epoch else { return }
        await persistPlaylistsToDisk()
    }

    func cachedPlaylistDetail(for playlist: PlaylistSummary) -> PlaylistDetail? {
        guard !playlist.isSmart else { return nil }
        guard let detail = library.playlistDetails[playlist.id],
              detail.changed == playlist.changed,
              detail.songCount == playlist.songCount else {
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

    func removeSongsFromPlaylist(playlistID: String, at indices: [Int]) async {
        guard confirmOfflineAction(), !isPlaylistReadOnly(id: playlistID) else { return }
        guard !indices.isEmpty else { return }
        guard let removedPairs = await applyOptimisticPlaylistRemoval(
            playlistID: playlistID,
            indices: indices
        ) else { return }

        guard let client, allowsNetworkRequests else {
            queueOfflineRemoveFromPlaylist(playlistID: playlistID, indices: indices)
            return
        }

        do {
            try await client.updatePlaylist(id: playlistID, removeIndexes: indices)
            await refreshPlaylists()
            if let serverSummary = library.playlists.first(where: { $0.id == playlistID }) {
                await applyServerPlaylistRemoval(playlistID: playlistID, serverSummary: serverSummary)
            }
        } catch where isTransientTransportError(error) {
            queueOfflineRemoveFromPlaylist(playlistID: playlistID, indices: indices)
        } catch {
            await rollbackPlaylistRemoval(playlistID: playlistID, removedPairs: removedPairs, error: error)
        }
    }

    private func applyOptimisticPlaylistRemoval(
        playlistID: String,
        indices: [Int]
    ) async -> [(index: Int, song: SubsonicSong)]? {
        guard var state = playlistLoadStates[playlistID] else { return nil }

        let sortedIndices = indices.sorted(by: >).filter { state.songs.indices.contains($0) }
        guard !sortedIndices.isEmpty else { return nil }

        var removedPairs: [(index: Int, song: SubsonicSong)] = []
        var totalDurationRemoved = 0

        for idx in sortedIndices {
            let removed = state.songs.remove(at: idx)
            removedPairs.append((index: idx, song: removed))
            totalDurationRemoved += (removed.duration ?? 0)
        }

        let newCount = state.songs.count
        state.songCount = newCount
        let newDuration = max(0, (state.detail?.duration ?? 0) - totalDurationRemoved)

        var updatedDetailToPersist: PlaylistDetail?
        if let oldDetail = state.detail {
            let updatedDetail = oldDetail.withEntries(state.songs, songCount: newCount, duration: newDuration)
            state.detail = updatedDetail
            cachePlaylistDetail(updatedDetail)
            syncPlaylistSummaryWithDetail(updatedDetail)
            updatedDetailToPersist = updatedDetail
        }

        playlistLoadStates[playlistID] = state

        if player.currentPlaylist?.id == playlistID {
            removeSongsFromActiveQueue(removedPairs)
        }

        if let updatedDetail = updatedDetailToPersist {
            await persistPlaylistDetailToDisk(updatedDetail)
            let repo = offlineRepository
            Task.detached(priority: .utility) {
                try? await repo?.savePlaylistDetail(updatedDetail)
            }
        }

        return removedPairs
    }

    private func removeSongsFromActiveQueue(_ removedPairs: [(index: Int, song: SubsonicSong)]) {
        var remainingCounts: [String: Int] = [:]
        for pair in removedPairs {
            remainingCounts[pair.song.id, default: 0] += 1
        }
        var indices = IndexSet()
        for qIdx in player.queue.indices.reversed() {
            let songID = player.queue[qIdx].id
            if let count = remainingCounts[songID], count > 0 {
                remainingCounts[songID] = count - 1
                indices.insert(qIdx)
            }
        }
        removeFromQueue(at: indices)
    }

    private func applyServerPlaylistRemoval(playlistID: String, serverSummary: PlaylistSummary) async {
        guard var current = playlistLoadStates[playlistID] else { return }
        current.changed = serverSummary.changed
        if let oldDetail = current.detail {
            let syncedDetail = oldDetail.withEntries(
                current.songs,
                songCount: serverSummary.songCount ?? oldDetail.songCount,
                duration: serverSummary.duration ?? oldDetail.duration,
                changed: serverSummary.changed
            )
            current.detail = syncedDetail
            await persistUpdatedPlaylistDetail(syncedDetail, saveOffline: false, syncSummary: false)
        }
        playlistLoadStates[playlistID] = current
    }

    private func rollbackPlaylistRemoval(
        playlistID: String,
        removedPairs: [(index: Int, song: SubsonicSong)],
        error: Error
    ) async {
        guard var rollbackState = playlistLoadStates[playlistID] else { return }
        for pair in removedPairs.reversed() {
            let insertIdx = min(pair.index, rollbackState.songs.count)
            rollbackState.songs.insert(pair.song, at: insertIdx)
        }
        rollbackState.songCount = rollbackState.songs.count
        if let oldDetail = rollbackState.detail {
            let totalDurationRemoved = removedPairs.reduce(0) { $0 + ($1.song.duration ?? 0) }
            let rolledBackDetail = oldDetail.withEntries(
                rollbackState.songs,
                duration: (oldDetail.duration ?? 0) + totalDurationRemoved
            )
            rollbackState.detail = rolledBackDetail
            await persistUpdatedPlaylistDetail(rolledBackDetail, saveOffline: true, syncSummary: true)
        }
        rollbackState.phase = .failed(error.localizedDescription)
        playlistLoadStates[playlistID] = rollbackState
    }

    func persistUpdatedPlaylistDetail(
        _ detail: PlaylistDetail,
        saveOffline: Bool = true,
        syncSummary: Bool = false
    ) async {
        cachePlaylistDetail(detail)
        await persistPlaylistDetailToDisk(detail)
        if saveOffline {
            try? await offlineRepository?.savePlaylistDetail(detail)
        }
        if syncSummary {
            syncPlaylistSummaryWithDetail(detail)
        }
    }

    func removeSongFromPlaylist(playlistID: String, at index: Int) async {
        await removeSongsFromPlaylist(playlistID: playlistID, at: [index])
    }

    func removeSong(
        _ song: SubsonicSong,
        from playlist: PlaylistSummary,
        at specificIndex: Int? = nil
    ) async {
        let playlistID = playlist.id
        var state = playlistLoadStates[playlistID]
        if state == nil || state?.songs.isEmpty == true {
            _ = await playlistSongs(for: playlist)
            state = playlistLoadStates[playlistID]
        }
        guard let songs = state?.songs, !songs.isEmpty else { return }

        let targetIndex: Int
        if let specificIndex, songs.indices.contains(specificIndex), songs[specificIndex].id == song.id {
            targetIndex = specificIndex
        } else if let found = songs.firstIndex(where: { $0.id == song.id }) {
            targetIndex = found
        } else {
            return
        }

        await removeSongFromPlaylist(playlistID: playlistID, at: targetIndex)
    }

    func duplicatePlaylist(_ playlist: PlaylistSummary) async {
        guard confirmOfflineAction() else { return }
        if playlist.isSmart {
            guard let rules = await loadServerRules(id: playlist.id) else { return }
            let newName = L10n.format("format.playlist.copyName", playlist.displayName)
            _ = try? await createServerPlaylist(name: newName, comment: playlist.comment, query: rules)
            return
        }
        guard let client else { return }
        let songs = await playlistSongs(for: playlist)
        let newName = L10n.format("format.playlist.copyName", playlist.displayName)
        let created = try? await client.createPlaylist(name: newName, songIds: songs.map(\.id))
        if let id = created?.id, let comment = playlist.comment, !comment.isEmpty {
            try? await client.updatePlaylist(id: id, comment: comment)
        }
        await refreshPlaylists()
    }

    func migrateLegacyLocalSmartPlaylists() async {
        guard let navidrome else { return }
        guard let data = UserDefaults.standard.data(forKey: "smartPlaylists"),
              let locals = try? JSONDecoder().decode([SmartPlaylist].self, from: data),
              !locals.isEmpty else { return }
        var remainingLocals: [SmartPlaylist] = []
        var migratedAny = false
        for local in locals {
            guard let query = local.query ?? local.resolvedQuery else { continue }
            do {
                _ = try await navidrome.createPlaylist(name: local.name, comment: nil, rules: query.ndjsonValue)
                migratedAny = true
            } catch {
                remainingLocals.append(local)
            }
        }
        if remainingLocals.isEmpty {
            UserDefaults.standard.removeObject(forKey: "smartPlaylists")
        } else if let encoded = try? JSONEncoder().encode(remainingLocals) {
            UserDefaults.standard.set(encoded, forKey: "smartPlaylists")
        }
        if migratedAny {
            await refreshPlaylists()
        }
    }

    func canEditPlaylist(_ playlist: PlaylistSummary) -> Bool {
        if playlist.isReadonly == true && !playlist.isSmart { return false }
        if let owner = playlist.owner, !owner.isEmpty {
            let current = effectiveUsername
            if !current.isEmpty && owner.localizedCaseInsensitiveCompare(current) != .orderedSame {
                return false
            }
        }
        return true
    }

    func deletePlaylist(_ playlist: PlaylistSummary) async {
        guard confirmOfflineAction() else { return }
        guard let client, allowsNetworkRequests else { return }
        do {
            try await client.deletePlaylist(id: playlist.id)
        } catch {
            return
        }
        if player.currentPlaylist?.id == playlist.id {
            player.playbackContext = nil
        }
        if nav.selectedPlaylist?.id == playlist.id {
            nav.selected = .playlists
            nav.selectedPlaylist = nil
        }
        nav.history.removeAll {
            if case .playlist(let p) = $0 { return p.id == playlist.id }
            return false
        }
        followedPlaylistIDs.remove(playlist.id)
        var recent = recentPlaylistIDs
        recent.removeAll { $0 == playlist.id }
        recentPlaylistIDs = recent
        try? await offlineRepository?.removePlaylist(id: playlist.id)
        invalidatePlaylistDetail(for: playlist.id)
        await refreshPlaylists()
    }

    func previewSmartQuery(_ query: SmartQuery) async throws -> [SubsonicSong] {
        guard let engine = smartPlaylistEngine else {
            throw SmartPlaylistError.notConnected
        }
        return try await engine.preview(query)
    }
}
