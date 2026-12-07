import AppKit
import Foundation
import NavidromeClient

@MainActor
struct SongActionContext {
    let app: AppState
    let song: SubsonicSong
    let playlist: PlaylistSummary?
    let playlistIndices: [Int]
    let targets: [SubsonicSong]
    let uniqueTargets: [SubsonicSong]

    init(
        app: AppState,
        song: SubsonicSong,
        selection: [SubsonicSong] = [],
        playlist: PlaylistSummary? = nil,
        playlistIndices: [Int] = []
    ) {
        self.app = app
        self.song = song
        self.playlist = playlist
        self.playlistIndices = Array(Set(playlistIndices)).sorted()
        let resolved = selection.isEmpty ? [song] : selection
        self.targets = resolved
        self.uniqueTargets = resolved.uniqued()
    }

    var effectivePlaylist: PlaylistSummary? {
        if let playlist { return playlist }
        if song.id == app.player.currentSong?.id {
            return app.player.currentPlaylist
        }
        return nil
    }

    var removablePlaylist: PlaylistSummary? {
        guard let target = effectivePlaylist,
              !target.isSmart,
              app.canEditPlaylist(target) else {
            return nil
        }
        return target
    }

    var isStarred: Bool {
        uniqueTargets.allSatisfy { app.isStarred($0) }
    }

    var sharedRating: Int? {
        guard let first = uniqueTargets.first else { return nil }
        let rating = app.effectiveRating(for: first)
        guard rating > 0 else { return nil }
        return uniqueTargets.allSatisfy { app.effectiveRating(for: $0) == rating } ? rating : nil
    }

    var primaryCached: Bool {
        uniqueTargets.allSatisfy { app.isCached($0) }
    }

    var primaryDownloading: Bool {
        uniqueTargets.allSatisfy { app.downloadingSongIDs.contains($0.id) }
    }

    var isPlayableOffline: Bool {
        uniqueTargets.allSatisfy { app.isPlayable($0) }
    }

    var editablePlaylists: [PlaylistSummary] {
        app.library.playlists.filter { !$0.isSmart && app.canEditPlaylist($0) }
    }

    var recentEditablePlaylists: [PlaylistSummary] {
        let recentIDs = app.recentPlaylistIDs
        return editablePlaylists
            .filter { recentIDs.contains($0.id) }
            .sorted { first, second in
                (recentIDs.firstIndex(of: first.id) ?? .max) < (recentIDs.firstIndex(of: second.id) ?? .max)
            }
    }

    func toggleStar() {
        guard app.confirmOfflineAction() else { return }
        let desired = !isStarred
        for target in uniqueTargets where app.isStarred(target) != desired {
            app.setStarred(desired, for: target, skipOfflineConfirm: true)
        }
    }

    func cancelDownload() {
        uniqueTargets.forEach { app.cancelSongDownload($0) }
    }

    func toggleDownload() {
        if primaryCached {
            uniqueTargets.forEach { target in Task { await app.removeFromCache(target) } }
        } else {
            app.cacheSongs(uniqueTargets)
        }
    }

    func rate(_ star: Int) {
        guard app.confirmOfflineAction() else { return }
        let desired = uniqueTargets.allSatisfy { app.effectiveRating(for: $0) == star } ? 0 : star
        for target in uniqueTargets {
            app.setRating(desired, for: target, skipOfflineConfirm: true)
        }
    }

    func removeFromPlaylist(_ targetPlaylist: PlaylistSummary) {
        guard app.confirmOfflineAction() else { return }
        Task {
            if !playlistIndices.isEmpty {
                await app.removeSongsFromPlaylist(
                    playlistID: targetPlaylist.id,
                    at: playlistIndices,
                    skipOfflineConfirm: true
                )
            } else if targets.count > 1 {
                await app.removeSongs(targets, from: targetPlaylist, skipOfflineConfirm: true)
            } else {
                await app.removeSong(song, from: targetPlaylist, at: nil, skipOfflineConfirm: true)
            }
        }
    }

    func copySummary() {
        let lines = targets.map { item in
            [item.displayTitle, item.artist, item.album].compactMap { $0 }.joined(separator: " — ")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}
