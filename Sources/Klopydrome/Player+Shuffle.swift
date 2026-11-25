import Foundation
import NavidromeClient

extension Player {
    var shuffleMode: ShuffleMode { shuffleState.mode }

    func toggleShuffle() {
        setShuffleEnabled(!shuffle)
    }

    func setShuffleEnabled(_ enabled: Bool) {
        shufflePreferenceEnabled = enabled
        if enabled {
            turnShuffleOn()
        } else {
            turnShuffleOff()
        }
    }

    func setShuffleMode(_ mode: ShuffleMode) {
        guard shuffleState.mode != mode else { return }
        let wasShuffling = shuffle
        if wasShuffling { turnShuffleOff() }
        shuffleState.mode = mode
        if wasShuffling { turnShuffleOn() }
    }

    private func turnShuffleOn() {
        guard hasQueue, !shuffle else { return }
        cancelCrossfade()
        resetPreloadedNext()
        shuffleState.originalQueue = queue
        var rest = queue
        let current: SubsonicSong?
        if queue.indices.contains(currentIndex) {
            current = rest.remove(at: currentIndex)
        } else {
            current = currentSong
        }
        let shuffled = shuffled(rest, by: shuffleState.mode)
        queue = [current].compactMap { $0 } + shuffled
        currentIndex = 0
        shuffle = true
    }

    private func turnShuffleOff() {
        guard shuffle else { return }
        cancelCrossfade()
        resetPreloadedNext()
        if let current = currentSong,
           let index = shuffleState.originalQueue.firstIndex(where: { $0.id == current.id }) {
            queue = shuffleState.originalQueue
            currentIndex = index
        } else if !shuffleState.originalQueue.isEmpty {
            if let current = currentSong {
                queue = [current] + shuffleState.originalQueue
            } else {
                queue = shuffleState.originalQueue
            }
            currentIndex = 0
        }
        shuffleState.originalQueue = []
        shuffle = false
    }

    private func shuffled(_ songs: [SubsonicSong], by mode: ShuffleMode) -> [SubsonicSong] {
        switch mode {
        case .songs:
            return songs.shuffled()
        case .albums:
            return shuffledBlocks(songs) { song in
                song.albumId ?? ((song.album ?? song.id) + "\\u{0}" + (song.artist ?? ""))
            }
        case .groups:
            return shuffledBlocks(songs) { song in
                song.albumArtist ?? song.artist ?? song.id
            }
        }
    }

    private func shuffledBlocks(
        _ songs: [SubsonicSong],
        key: (SubsonicSong) -> String
    ) -> [SubsonicSong] {
        var keys: [String] = []
        var blocks: [String: [SubsonicSong]] = [:]
        for song in songs {
            let value = key(song)
            if blocks[value] == nil { keys.append(value) }
            blocks[value, default: []].append(song)
        }
        return keys.shuffled().flatMap { blocks[$0] ?? [] }
    }
}

enum ShuffleMode: String, CaseIterable, Identifiable {
    case songs
    case albums
    case groups

    var id: String { rawValue }

    var label: String {
        switch self {
        case .songs: return "Songs"
        case .albums: return "Albums"
        case .groups: return "Groups"
        }
    }
}

@MainActor
final class ShuffleState {
    var mode: ShuffleMode = .songs
    var originalQueue: [SubsonicSong] = []
}
