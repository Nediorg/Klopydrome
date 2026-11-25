import AppKit
import Foundation
import NavidromeClient

@MainActor
struct SongActionContext {
    let app: AppState
    let song: SubsonicSong
    let playlist: PlaylistSummary?
    let playlistIndex: Int?
    let targets: [SubsonicSong]

    init(
        app: AppState,
        song: SubsonicSong,
        selection: [SubsonicSong] = [],
        playlist: PlaylistSummary? = nil,
        playlistIndex: Int? = nil
    ) {
        self.app = app
        self.song = song
        self.playlist = playlist
        self.playlistIndex = playlistIndex
        self.targets = selection.isEmpty ? [song] : selection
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
              !(target.isReadonly ?? false),
              !target.isSmart else {
            return nil
        }
        return target
    }

    var isStarred: Bool { app.isStarred(song) }

    var primaryCached: Bool {
        targets.count > 1 ? targets.allSatisfy { app.isCached($0) } : app.isCached(song)
    }

    var primaryDownloading: Bool {
        targets.count > 1
            ? targets.allSatisfy { app.downloadingSongIDs.contains($0.id) }
            : app.downloadingSongIDs.contains(song.id)
    }

    var isPlayableOffline: Bool {
        targets.allSatisfy { app.isPlayable($0) }
    }

    var editablePlaylists: [PlaylistSummary] {
        app.library.playlists.filter { !($0.isReadonly ?? false) && !$0.isSmart }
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
        targets.forEach { app.toggleStar($0, skipOfflineConfirm: true) }
    }

    func cancelDownload() {
        targets.forEach { app.cancelSongDownload($0) }
    }

    func toggleDownload() {
        if primaryCached {
            targets.forEach { target in Task { await app.removeFromCache(target) } }
        } else {
            app.cacheSongs(targets)
        }
    }

    func rate(_ star: Int) {
        guard app.confirmOfflineAction() else { return }
        targets.forEach {
            app.setRating(
                star == app.effectiveRating(for: $0) ? 0 : star,
                for: $0,
                skipOfflineConfirm: true
            )
        }
    }

    func removeFromPlaylist(_ targetPlaylist: PlaylistSummary) {
        guard app.confirmOfflineAction() else { return }
        Task {
            await app.removeSong(song, from: targetPlaylist, at: playlistIndex)
        }
    }

    func copySummary() {
        let parts = [song.displayTitle, song.artist, song.album].compactMap { $0 }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(parts.joined(separator: " — "), forType: .string)
    }
}
