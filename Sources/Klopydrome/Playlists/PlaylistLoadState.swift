import Foundation
import NavidromeClient

struct PlaylistLoadState {
    enum Phase: Equatable {
        case idle
        case loading
        case syncing
        case complete
        case failed(String)
    }

    var changed: String?
    var songCount: Int?
    var detail: PlaylistDetail?
    var songs: [SubsonicSong] = []
    var phase: Phase = .idle

    var isLoading: Bool { phase == .loading }
    var isSyncing: Bool { phase == .syncing }
    var isComplete: Bool { phase == .complete }
    var error: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    init(summary: PlaylistSummary, existing: PlaylistLoadState? = nil) {
        changed = summary.changed
        songCount = summary.songCount
        detail = existing?.detail
        songs = existing?.songs ?? []
    }

    func matches(_ summary: PlaylistSummary) -> Bool {
        phase == .complete && !songs.isEmpty && changed == summary.changed && songCount == summary.songCount
    }
}
