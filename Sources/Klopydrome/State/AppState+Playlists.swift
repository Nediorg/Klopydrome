import Foundation
import NavidromeClient

extension AppState {
    func isPlaylistReadOnly(id playlistID: String) -> Bool {
        guard let target = library.playlists.first(where: { $0.id == playlistID }) else { return false }
        return target.isSmart || (target.isReadonly ?? false)
    }

    func addToPlaylist(
        _ songs: [SubsonicSong],
        playlistID: String,
        skipOfflineConfirm: Bool = false
    ) async {
        guard skipOfflineConfirm || confirmOfflineAction(), !isPlaylistReadOnly(id: playlistID) else { return }
        let epoch = activeSessionEpoch
        if let client, allowsNetworkRequests {
            do {
                try await client.updatePlaylist(id: playlistID, addSongIds: songs.map(\.id))
                guard activeSessionEpoch == epoch else { return }
                recordRecentPlaylist(playlistID)
                invalidatePlaylistDetail(for: playlistID)
                await refreshPlaylists()
                guard activeSessionEpoch == epoch else { return }
                let isCurrent = nav.selectedPlaylist?.id == playlistID || nav.history.last?.playlistID == playlistID
                if let updated = library.playlists.first(where: { $0.id == playlistID }) {
                    if isCurrent { await reloadPlaylist(updated) }
                    guard activeSessionEpoch == epoch else { return }
                    await cacheAddedPlaylistSongsIfNeeded(
                        updated, songs: songs, client: client, isCurrent: isCurrent, epoch: epoch
                    )
                }
            } catch where isTransientTransportError(error) {
                guard activeSessionEpoch == epoch else { return }
                await applyOfflineAddToPlaylist(songs: songs, playlistID: playlistID)
            } catch {
                return
            }
        } else {
            await applyOfflineAddToPlaylist(songs: songs, playlistID: playlistID)
        }
    }

    private func cacheAddedPlaylistSongsIfNeeded(
        _ playlist: PlaylistSummary,
        songs: [SubsonicSong],
        client: SubsonicClient,
        isCurrent: Bool,
        epoch: UUID
    ) async {
        guard serverConfig.cacheEnabled,
              serverConfig.effectiveCachePlaylists,
              followedPlaylistIDs.contains(playlist.id),
              !songs.isEmpty else { return }
        if !isCurrent, let detail = try? await client.getPlaylist(id: playlist.id) {
            guard activeSessionEpoch == epoch else { return }
            try? await offlineRepository?.savePlaylistDetail(detail)
        }
        guard activeSessionEpoch == epoch else { return }
        startDownloadTask(
            kind: .playlist(playlist: playlist),
            coverArt: playlist.coverArt ?? songs.first?.coverArt,
            songs: songs
        )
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
    ) async throws -> PlaylistDetail? {
        guard confirmOfflineAction() else { return nil }
        let epoch = activeSessionEpoch
        if let client, allowsNetworkRequests {
            do {
                let created = try await client.createPlaylist(name: name, songIds: songs.map(\.id))
                guard activeSessionEpoch == epoch else { return created }
                recordRecentPlaylist(created.id)
                if (comment != nil && !comment!.isEmpty) || isPublic {
                    try? await client.updatePlaylist(id: created.id, comment: comment, isPublic: isPublic)
                }
                guard activeSessionEpoch == epoch else { return created }
                await refreshPlaylists()
                return created
            } catch where isTransientTransportError(error) {
                guard activeSessionEpoch == epoch else { return nil }
                return await applyOfflineCreatePlaylist(name: name, songs: songs, comment: comment, isPublic: isPublic)
            }
        }
        return await applyOfflineCreatePlaylist(name: name, songs: songs, comment: comment, isPublic: isPublic)
    }

    @discardableResult
    private func applyOfflineCreatePlaylist(
        name: String,
        songs: [SubsonicSong],
        comment: String?,
        isPublic: Bool
    ) async -> PlaylistDetail {
        let tempID = "offline_\(UUID().uuidString)"
        queueOfflineCreatePlaylist(tempID: tempID, name: name, songIDs: songs.map(\.id), comment: comment, isPublic: isPublic)
        let totalDuration = songs.reduce(0) { $0 + ($1.duration ?? 0) }
        let localSummary = PlaylistSummary(
            id: tempID,
            name: name,
            comment: comment,
            songCount: songs.count,
            duration: totalDuration,
            isPublic: isPublic
        )
        library.playlists.insert(localSummary, at: 0)
        recordRecentPlaylist(tempID)
        let detail = PlaylistDetail(
            id: tempID,
            name: name,
            comment: comment,
            songCount: songs.count,
            duration: totalDuration,
            isPublic: isPublic,
            entry: songs
        )
        if let offlineRepository {
            try? await offlineRepository.savePlaylistDetail(detail)
        }
        return detail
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

    func removeSongsFromPlaylist(playlistID: String, at indices: [Int], skipOfflineConfirm: Bool = false) async {
        guard skipOfflineConfirm || confirmOfflineAction(), !isPlaylistReadOnly(id: playlistID), !indices.isEmpty else {
            return
        }
        guard let removedPairs = await applyOptimisticPlaylistRemoval(
            playlistID: playlistID,
            indices: indices
        ) else { return }

        guard let client, allowsNetworkRequests else {
            queueOfflineRemoveFromPlaylist(playlistID: playlistID, indices: indices)
            return
        }

        let epoch = activeSessionEpoch
        do {
            try await client.updatePlaylist(id: playlistID, removeIndexes: indices)
            guard activeSessionEpoch == epoch else { return }
            await refreshPlaylists()
            guard activeSessionEpoch == epoch else { return }
            if let serverSummary = library.playlists.first(where: { $0.id == playlistID }) {
                await applyServerPlaylistRemoval(playlistID: playlistID, serverSummary: serverSummary)
            }
        } catch where isTransientTransportError(error) {
            guard activeSessionEpoch == epoch else { return }
            queueOfflineRemoveFromPlaylist(playlistID: playlistID, indices: indices)
        } catch {
            guard activeSessionEpoch == epoch else { return }
            await rollbackPlaylistRemoval(playlistID: playlistID, removedPairs: removedPairs, error: error)
        }
    }

    private func applyOptimisticPlaylistRemoval(
        playlistID: String,
        indices: [Int]
    ) async -> [(index: Int, song: SubsonicSong)]? {
        guard var state = playlistLoadStates[playlistID] else { return nil }

        let sortedIndices = Set(indices).filter { state.songs.indices.contains($0) }.sorted(by: >)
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

    private func ensureLoadedPlaylistSongs(for playlist: PlaylistSummary) async -> [SubsonicSong] {
        if let loaded = playlistLoadStates[playlist.id]?.songs, !loaded.isEmpty {
            return loaded
        }
        _ = await playlistSongs(for: playlist)
        return playlistLoadStates[playlist.id]?.songs ?? []
    }

    func removeSong(
        _ song: SubsonicSong,
        from playlist: PlaylistSummary,
        at specificIndex: Int? = nil,
        skipOfflineConfirm: Bool = false
    ) async {
        let songs = await ensureLoadedPlaylistSongs(for: playlist)
        if let specificIndex, songs.indices.contains(specificIndex), songs[specificIndex].id == song.id {
            await removeSongsFromPlaylist(playlistID: playlist.id, at: [specificIndex], skipOfflineConfirm: skipOfflineConfirm)
            return
        }
        await removeSongs([song], from: playlist, skipOfflineConfirm: skipOfflineConfirm)
    }

    func removeSongs(_ targets: [SubsonicSong], from playlist: PlaylistSummary, skipOfflineConfirm: Bool = false) async {
        guard !targets.isEmpty else { return }
        let songs = await ensureLoadedPlaylistSongs(for: playlist)
        guard !songs.isEmpty else { return }
        var remaining = Dictionary(targets.map { ($0.id, 1) }, uniquingKeysWith: +)
        let indices = songs.enumerated().compactMap { idx, item -> Int? in
            guard let needed = remaining[item.id], needed > 0 else { return nil }
            remaining[item.id] = needed - 1
            return idx
        }
        guard !indices.isEmpty else { return }
        await removeSongsFromPlaylist(playlistID: playlist.id, at: indices, skipOfflineConfirm: skipOfflineConfirm)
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

    func togglePlaylistVisibility(_ playlist: PlaylistSummary) async {
        guard let client else { return }
        try? await client.updatePlaylist(id: playlist.id, isPublic: !(playlist.isPublic ?? false))
        invalidatePlaylistDetail(for: playlist.id)
        await refreshPlaylists()
        if let updated = library.playlists.first(where: { $0.id == playlist.id }) {
            await reloadPlaylist(updated)
        }
    }
}
