import Foundation
import NavidromeClient

extension AppState {
    func toggleStar<T: Starable>(_ item: T, skipOfflineConfirm: Bool = false) {
        if !skipOfflineConfirm, !confirmOfflineAction() { return }
        let willStar = !isStarred(item)
        withMutation(keyPath: \.starOverrides) { starOverrides[item.id] = willStar }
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
        return starOverrides[item.id] ?? (item.starred?.isEmpty == false)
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
        toggleFollow(id: playlist.id, skipOfflineConfirm: skipOfflineConfirm)
    }

    func toggleFollow(_ playlist: PlaylistDetail, skipOfflineConfirm: Bool = false) {
        toggleFollow(id: playlist.id, skipOfflineConfirm: skipOfflineConfirm)
    }

    func toggleFollow(id: String, skipOfflineConfirm: Bool = false) {
        if !skipOfflineConfirm, !confirmOfflineAction() { return }
        let willFollow = !followedPlaylistIDs.contains(id)
        if willFollow {
            followedPlaylistIDs.insert(id)
        } else {
            followedPlaylistIDs.remove(id)
        }
        if isOfflineSession {
            queueOfflineStar(id: id, kind: .playlist, isStarred: willFollow)
        }
    }
}
