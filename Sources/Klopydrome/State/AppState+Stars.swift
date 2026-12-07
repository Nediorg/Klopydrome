import Foundation
import NavidromeClient

extension AppState {
    func toggleStar<T: Starable>(_ item: T, skipOfflineConfirm: Bool = false) {
        setStarred(!isStarred(item), for: item, skipOfflineConfirm: skipOfflineConfirm)
    }

    func setStarred<T: Starable>(_ willStar: Bool, for item: T, skipOfflineConfirm: Bool = false) {
        if !skipOfflineConfirm, !confirmOfflineAction() { return }
        let key = OfflineMutations.starKey(id: item.id, kind: item.starKind)
        withMutation(keyPath: \.starOverrides) { starOverrides[key] = willStar }
        if willStar {
            autoCacheStarredItemIfNeeded(item)
        }
        guard let client, !isOfflineSession else {
            queueOfflineStar(id: item.id, kind: item.starKind, isStarred: willStar)
            return
        }
        pushStarToServer(client: client, id: item.id, kind: item.starKind, willStar: willStar)
    }

    func isStarred<T: Starable>(_ item: T) -> Bool {
        access(keyPath: \.starOverrides)
        let key = OfflineMutations.starKey(id: item.id, kind: item.starKind)
        return starOverrides[key] ?? starOverrides[item.id] ?? (item.starred?.isEmpty == false)
    }

    func effectiveRating(for song: SubsonicSong) -> Int {
        access(keyPath: \.ratingOverrides)
        return ratingOverrides[song.id] ?? song.userRating ?? 0
    }

    func setRating(_ rating: Int, for song: SubsonicSong, skipOfflineConfirm: Bool = false) {
        if !skipOfflineConfirm, !confirmOfflineAction() { return }
        let clamped = min(max(rating, 0), 5)
        withMutation(keyPath: \.ratingOverrides) { ratingOverrides[song.id] = clamped }
        guard let client, !isOfflineSession else {
            queueOfflineRating(songID: song.id, rating: clamped)
            return
        }
        pushRatingToServer(client: client, id: song.id, rating: clamped)
    }

    func loadFollowedPlaylists() {
        let scopedKey = "\(followedKey).\(effectiveStorageKey)"
        let ids = UserDefaults.standard.stringArray(forKey: scopedKey)
            ?? (serverProfiles.count <= 1 ? UserDefaults.standard.stringArray(forKey: followedKey) : nil)
            ?? []
        isLoadingFollowedPlaylists = true
        followedPlaylistIDs = Set(ids)
        isLoadingFollowedPlaylists = false
    }

    func saveFollowedPlaylists() {
        let scopedKey = "\(followedKey).\(effectiveStorageKey)"
        UserDefaults.standard.set(Array(followedPlaylistIDs).sorted(), forKey: scopedKey)
    }

    func isFollowed(_ playlist: PlaylistSummary) -> Bool {
        followedPlaylistIDs.contains(playlist.id)
    }

    func isFollowed(_ playlist: PlaylistDetail) -> Bool {
        followedPlaylistIDs.contains(playlist.id)
    }

    func toggleFollow(_ playlist: PlaylistSummary, skipOfflineConfirm: Bool = false) {
        toggleFollow(id: playlist.id, summary: playlist, skipOfflineConfirm: skipOfflineConfirm)
    }

    func toggleFollow(_ playlist: PlaylistDetail, skipOfflineConfirm: Bool = false) {
        let summary = PlaylistSummary(
            id: playlist.id,
            name: playlist.name,
            comment: playlist.comment,
            owner: playlist.owner,
            coverArt: playlist.coverArt,
            songCount: playlist.songCount,
            duration: playlist.duration,
            isPublic: playlist.isPublic
        )
        toggleFollow(id: playlist.id, summary: summary, skipOfflineConfirm: skipOfflineConfirm)
    }

    func toggleFollow(id: String, summary: PlaylistSummary? = nil, skipOfflineConfirm: Bool = false) {
        if !skipOfflineConfirm, !confirmOfflineAction() { return }
        let willFollow = !followedPlaylistIDs.contains(id)
        if willFollow {
            followedPlaylistIDs.insert(id)
            if serverConfig.cacheEnabled, serverConfig.effectiveCachePlaylists,
               !isOfflineSession,
               let target = summary ?? library.playlists.first(where: { $0.id == id }) {
                cachePlaylist(target)
            }
        } else {
            followedPlaylistIDs.remove(id)
        }
        if isOfflineSession {
            queueOfflineStar(id: id, kind: .playlist, isStarred: willFollow)
        }
    }
}
