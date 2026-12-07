import Foundation
import NavidromeClient
import os

extension AppState {
    func ensureOfflineMutationStore() -> OfflineMutationStore? {
        if let offlineMutationStore { return offlineMutationStore }
        let storageCandidate: String? = {
            if let currentOfflineHost, !currentOfflineHost.isEmpty {
                return currentOfflineHost
            }
            guard !serverConfig.url.isEmpty else { return nil }
            return effectiveStorageKey
        }()
        guard let host = storageCandidate, !host.isEmpty else { return nil }
        let store = OfflineMutationStore(serverHost: host)
        self.offlineMutationStore = store
        return store
    }

    func restorePendingOfflineMutations() async {
        guard let store = ensureOfflineMutationStore() else { return }
        let mutations = await store.currentMutations()
        if !mutations.stars.isEmpty {
            withMutation(keyPath: \.starOverrides) {
                for (_, star) in mutations.stars {
                    if star.kind == .playlist {
                        if star.isStarred {
                            followedPlaylistIDs.insert(star.id)
                        } else {
                            followedPlaylistIDs.remove(star.id)
                        }
                    } else {
                        let key = OfflineMutations.starKey(id: star.id, kind: star.kind)
                        starOverrides[key] = star.isStarred
                    }
                }
            }
        }
        if !mutations.ratings.isEmpty {
            withMutation(keyPath: \.ratingOverrides) {
                for (id, rating) in mutations.ratings {
                    ratingOverrides[id] = rating.rating
                }
            }
        }
    }

    @discardableResult
    func queueOfflineStar(id: String, kind: StarKind, isStarred: Bool) -> Task<Void, Never>? {
        guard let store = ensureOfflineMutationStore() else { return nil }
        return Task { await store.recordStar(id: id, kind: kind, isStarred: isStarred) }
    }

    func pushStarToServer(client: SubsonicClient, id: String, kind: StarKind, willStar: Bool) {
        guard kind != .playlist else { return }
        let capturedClient = client
        let epoch = activeSessionEpoch
        Task(priority: .userInitiated) {
            do {
                try await sendStar(client: capturedClient, id: id, kind: kind, isStarred: willStar)
            } catch is CancellationError {
                return
            } catch {
                Self.offlineMutationLog.error(
                    "star push failed \(id, privacy: .public): \(String(describing: error), privacy: .public)"
                )
                await MainActor.run {
                    guard self.activeSessionEpoch == epoch else { return }
                    _ = self.queueOfflineStar(id: id, kind: kind, isStarred: willStar)
                }
            }
        }
    }

    @discardableResult
    func queueOfflineRating(songID: String, rating: Int) -> Task<Void, Never>? {
        guard let store = ensureOfflineMutationStore() else { return nil }
        return Task { await store.recordRating(songID: songID, rating: rating) }
    }

    @discardableResult
    func queueOfflineAddToPlaylist(playlistID: String, songIDs: [String]) -> Task<Void, Never>? {
        guard !isPlaylistReadOnly(id: playlistID),
              let store = ensureOfflineMutationStore() else { return nil }
        return Task { await store.recordPlaylistAdd(playlistID: playlistID, songIDs: songIDs) }
    }

    @discardableResult
    func queueOfflineCreatePlaylist(
        tempID: String? = nil,
        name: String,
        songIDs: [String],
        comment: String?,
        isPublic: Bool = false
    ) -> Task<Void, Never>? {
        guard let store = ensureOfflineMutationStore() else { return nil }
        return Task {
            await store.recordPlaylistCreate(tempID: tempID, name: name, songIDs: songIDs, comment: comment, isPublic: isPublic)
        }
    }

    @discardableResult
    func queueOfflineRemoveFromPlaylist(playlistID: String, indices: [Int]) -> Task<Void, Never>? {
        guard !isPlaylistReadOnly(id: playlistID),
              let store = ensureOfflineMutationStore() else { return nil }
        return Task { await store.recordPlaylistRemove(playlistID: playlistID, indices: indices) }
    }

    func pushRatingToServer(client: SubsonicClient, id: String, rating: Int) {
        let capturedClient = client
        let epoch = activeSessionEpoch
        Task(priority: .userInitiated) {
            do {
                try await capturedClient.setRating(rating, id: id)
            } catch is CancellationError {
                return
            } catch {
                Self.offlineMutationLog.error(
                    "rating push failed \(id, privacy: .public): \(String(describing: error), privacy: .public)"
                )
                await MainActor.run {
                    guard self.activeSessionEpoch == epoch else { return }
                    _ = self.queueOfflineRating(songID: id, rating: rating)
                }
            }
        }
    }

    func flushOfflineMutations(
        promptUser: Bool = true,
        context: PendingMutationsContext? = nil
    ) async {
        guard !isFlushingOfflineMutations else { return }
        guard let client, let store = ensureOfflineMutationStore() else { return }
        let epoch = activeSessionEpoch
        isFlushingOfflineMutations = true
        defer { isFlushingOfflineMutations = false }

        let mutations = await store.currentMutations()
        guard activeSessionEpoch == epoch, !mutations.isEmpty else { return }

        if promptUser && !serverConfig.effectiveSuppressOfflinePrompts {
            let choice = promptPendingMutationsConfirmation(mutations: mutations, context: context)
            switch choice {
            case .apply:
                break
            case .discard:
                await discardPendingMutations(store: store, mutations: mutations)
                return
            }
        }

        await drainPendingMutations(client: client, store: store, initial: mutations, epoch: epoch)
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func drainPendingMutations(
        client: SubsonicClient,
        store: OfflineMutationStore,
        initial: OfflineMutations,
        epoch: UUID
    ) async {
        var pending = initial
        for _ in 0..<5 where !pending.isEmpty && activeSessionEpoch == epoch {
            let before = pending
            if !pending.playlists.isEmpty {
                await flushQueuedPlaylists(client: client, store: store, playlists: pending.playlists, epoch: epoch)
            }
            guard activeSessionEpoch == epoch else { break }
            if !pending.stars.isEmpty {
                await flushQueuedStars(client: client, store: store, stars: pending.stars)
            }
            guard activeSessionEpoch == epoch else { break }
            if !pending.ratings.isEmpty {
                await flushQueuedRatings(client: client, store: store, ratings: pending.ratings)
            }
            guard activeSessionEpoch == epoch else { break }
            let remaining = await store.currentMutations()
            if remaining == before { break }
            pending = remaining
        }
    }

    func discardPendingMutations(
        store: OfflineMutationStore?,
        mutations: OfflineMutations
    ) async {
        await store?.clear()
        withMutation(keyPath: \.starOverrides) { starOverrides.removeAll() }
        withMutation(keyPath: \.ratingOverrides) { ratingOverrides.removeAll() }
        for (_, star) in mutations.stars where star.kind == .playlist {
            if star.isStarred {
                followedPlaylistIDs.remove(star.id)
            } else {
                followedPlaylistIDs.insert(star.id)
            }
        }
        let tempPlaylistIDs = Set(
            mutations.playlists.compactMap { action -> String? in
                guard action.type == .create, let pid = action.playlistID, pid.hasPrefix("offline_") else {
                    return nil
                }
                return pid
            }
        )
        if !tempPlaylistIDs.isEmpty {
            library.playlists.removeAll { tempPlaylistIDs.contains($0.id) }
            for tempID in tempPlaylistIDs {
                library.playlistDetails.removeValue(forKey: tempID)
                playlistLoadStates.removeValue(forKey: tempID)
                try? await offlineRepository?.removePlaylist(id: tempID)
            }
        }
    }

    private func executeQueuedPlaylistAction(
        _ action: QueuedPlaylistAction,
        client: SubsonicClient
    ) async throws -> String? {
        switch action.type {
        case .addSongs:
            guard let playlistID = action.playlistID else { return nil }
            try await client.updatePlaylist(id: playlistID, addSongIds: action.songIDs)
            return nil
        case .create:
            guard let name = action.playlistName else { return nil }
            let created = try await client.createPlaylist(name: name, songIds: action.songIDs)
            let hasComment = (action.comment != nil && !action.comment!.isEmpty)
            let isPublic = (action.isPublic == true)
            if hasComment || isPublic {
                try? await client.updatePlaylist(
                    id: created.id,
                    comment: action.comment,
                    isPublic: isPublic
                )
            }
            if let tempID = action.playlistID {
                try? await offlineRepository?.removePlaylist(id: tempID)
            }
            return created.id
        case .removeSongs:
            guard let playlistID = action.playlistID, let indices = action.indices else { return nil }
            try await client.updatePlaylist(id: playlistID, removeIndexes: indices)
            return nil
        }
    }

    private struct PlaylistFlushState {
        var applied = Set<String>()
        var resolved: [String: String] = [:]
        var blocked = Set<String>()
        var dropped = Set<String>()
    }

    private func flushQueuedPlaylists(
        client: SubsonicClient,
        store: OfflineMutationStore,
        playlists: [QueuedPlaylistAction],
        epoch: UUID
    ) async {
        var state = PlaylistFlushState()
        for action in playlists {
            guard activeSessionEpoch == epoch else { break }
            if let pid = action.playlistID, state.dropped.contains(pid) {
                state.applied.insert(action.id)
                continue
            }
            if shouldDeferOfflinePlaylistAction(action, playlists: playlists, state: state) {
                continue
            }
            let effectiveAction = resolvePlaylistAction(action, resolved: state.resolved)
            do {
                if let newRealID = try await executeQueuedPlaylistAction(effectiveAction, client: client),
                   let tempID = action.playlistID {
                    state.resolved[tempID] = newRealID
                    await store.rewritePlaylistID(from: tempID, to: newRealID)
                }
                state.applied.insert(action.id)
            } catch is CancellationError {
                break
            } catch {
                recordPlaylistFlushFailure(error: error, action: action, effectiveAction: effectiveAction, state: &state)
            }
        }
        if !state.applied.isEmpty {
            await store.removePlaylists(ids: state.applied)
            if activeSessionEpoch == epoch { await refreshPlaylists() }
        }
    }

    private func recordPlaylistFlushFailure(
        error: Error,
        action: QueuedPlaylistAction,
        effectiveAction: QueuedPlaylistAction,
        state: inout PlaylistFlushState
    ) {
        Self.offlineMutationLog.error(
            "flush playlist failed for \(action.id, privacy: .public): \(String(describing: error), privacy: .public)"
        )
        if let pid = action.playlistID { state.blocked.insert(pid) }
        if let pid = effectiveAction.playlistID { state.blocked.insert(pid) }
        if shouldDropFailedPlaylistAction(error: error, action: effectiveAction) {
            state.applied.insert(action.id)
            if action.type == .create, let tempID = action.playlistID {
                state.dropped.insert(tempID)
            }
        }
    }

    private func shouldDeferOfflinePlaylistAction(
        _ action: QueuedPlaylistAction,
        playlists: [QueuedPlaylistAction],
        state: PlaylistFlushState
    ) -> Bool {
        guard let pid = action.playlistID else { return false }
        if state.blocked.contains(pid) { return true }
        if let mapped = state.resolved[pid], state.blocked.contains(mapped) { return true }
        guard action.type != .create,
              pid.hasPrefix("offline_"),
              state.resolved[pid] == nil else {
            return false
        }
        return playlists.contains { $0.type == .create && $0.playlistID == pid }
    }

    private func resolvePlaylistAction(
        _ action: QueuedPlaylistAction,
        resolved: [String: String]
    ) -> QueuedPlaylistAction {
        guard let pid = action.playlistID, let realID = resolved[pid] else { return action }
        return QueuedPlaylistAction(
            id: action.id, type: action.type, playlistID: realID, playlistName: action.playlistName,
            songIDs: action.songIDs, indices: action.indices, comment: action.comment,
            isPublic: action.isPublic, timestamp: action.timestamp
        )
    }

    private func isPermanentMutationError(_ error: Error) -> Bool {
        if let subError = error as? SubsonicError {
            switch subError {
            case .server(let code, _):
                return code == 10 || code == 50 || code == 70
            case .http(let status):
                return status == 400 || status == 403 || status == 404 || status == 422
            default:
                return false
            }
        }
        return false
    }

    private func shouldDropFailedPlaylistAction(error: Error, action: QueuedPlaylistAction) -> Bool {
        if let playlistID = action.playlistID, isPlaylistReadOnly(id: playlistID) {
            return true
        }
        return isPermanentMutationError(error)
    }

    private func flushQueuedStars(
        client: SubsonicClient,
        store: OfflineMutationStore,
        stars: [String: QueuedStarAction]
    ) async {
        var appliedTimestamps: [String: Date] = [:]
        for (key, star) in stars {
            do {
                try await sendStarRequest(client: client, star: star)
                appliedTimestamps[key] = star.timestamp
            } catch is CancellationError {
                break
            } catch {
                Self.offlineMutationLog.error(
                    "flush star failed for \(key, privacy: .public): \(String(describing: error), privacy: .public)"
                )
                if isPermanentMutationError(error) {
                    appliedTimestamps[key] = star.timestamp
                }
            }
        }
        if !appliedTimestamps.isEmpty {
            await store.removeStars(matching: appliedTimestamps)
            withMutation(keyPath: \.starOverrides) {
                for key in appliedTimestamps.keys {
                    if let star = stars[key], star.kind != .playlist {
                        let overrideKey = OfflineMutations.starKey(id: star.id, kind: star.kind)
                        if starOverrides[overrideKey] == star.isStarred {
                            starOverrides.removeValue(forKey: overrideKey)
                        }
                        if starOverrides[star.id] == star.isStarred {
                            starOverrides.removeValue(forKey: star.id)
                        }
                    }
                }
            }
        }
    }

    func sendStar(client: SubsonicClient, id: String, kind: StarKind, isStarred: Bool) async throws {
        switch (kind, isStarred) {
        case (.song, true): try await client.star(songIds: [id])
        case (.song, false): try await client.unstar(songIds: [id])
        case (.album, true): try await client.star(albumIds: [id])
        case (.album, false): try await client.unstar(albumIds: [id])
        case (.artist, true): try await client.star(artistIds: [id])
        case (.artist, false): try await client.unstar(artistIds: [id])
        case (.playlist, _): break
        }
    }

    private func sendStarRequest(client: SubsonicClient, star: QueuedStarAction) async throws {
        try await sendStar(client: client, id: star.id, kind: star.kind, isStarred: star.isStarred)
    }

    private func flushQueuedRatings(
        client: SubsonicClient,
        store: OfflineMutationStore,
        ratings: [String: QueuedRatingAction]
    ) async {
        var appliedTimestamps: [String: Date] = [:]
        for (songID, rating) in ratings {
            do {
                try await client.setRating(rating.rating, id: songID)
                appliedTimestamps[songID] = rating.timestamp
            } catch is CancellationError {
                break
            } catch {
                let desc = String(describing: error)
                Self.offlineMutationLog.error(
                    "flush rating failed for \(songID, privacy: .public): \(desc, privacy: .public)"
                )
                if isPermanentMutationError(error) {
                    appliedTimestamps[songID] = rating.timestamp
                }
            }
        }
        if !appliedTimestamps.isEmpty {
            await store.removeRatings(matching: appliedTimestamps)
            withMutation(keyPath: \.ratingOverrides) {
                for id in appliedTimestamps.keys {
                    if let rating = ratings[id], ratingOverrides[id] == rating.rating {
                        ratingOverrides.removeValue(forKey: id)
                    }
                }
            }
        }
    }

    private nonisolated static let offlineMutationLog = Logger(
        subsystem: "app.klopydrome",
        category: "offline-mutations"
    )
}
