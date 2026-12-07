import Foundation
import NavidromeClient

struct DownloadTask: Identifiable, Equatable {
    enum Kind: Equatable {
        case album(album: SubsonicAlbum)
        case playlist(playlist: PlaylistSummary)
        case genre(name: String)
        case track(song: SubsonicSong)
        case batch(title: String)
    }

    enum State: Equatable {
        case queued
        case active
        case waitingForNetwork
        case completed
    }

    let id: UUID
    let kind: Kind
    var coverArt: String?
    var songs: [SubsonicSong]
    var completedSongIDs: Set<String> = []
    var failedSongIDs: Set<String> = []
    var currentSongID: String?
    var state: State = .queued

    var totalCount: Int { songs.count }
    var completedCount: Int { completedSongIDs.count }

    var currentSong: SubsonicSong? {
        guard let currentSongID else { return nil }
        return songs.first(where: { $0.id == currentSongID })
    }

    var categoryTitle: String {
        switch kind {
        case .album: return "Album".localized
        case .playlist: return "Playlist".localized
        case .genre: return "Genre".localized
        case .track: return "Song".localized
        case .batch: return "Songs".localized
        }
    }

    var title: String {
        switch kind {
        case .album(let album): return album.displayName
        case .playlist(let playlist): return playlist.displayName
        case .genre(let name): return name
        case .track(let song): return song.displayTitle
        case .batch(let title): return title
        }
    }

    var currentSongSubtitle: String {
        if state == .waitingForNetwork {
            return "Offline".localized
        }
        if let currentSong {
            if let artist = currentSong.artist, !artist.isEmpty {
                return "\(artist) — \(currentSong.displayTitle)"
            }
            return currentSong.displayTitle
        }
        return categoryTitle
    }

    var subtitle: String {
        switch kind {
        case .album, .playlist, .genre, .batch:
            if totalCount > 1 {
                return "\(categoryTitle) • \(completedCount)/\(totalCount)"
            } else {
                return categoryTitle
            }
        case .track(let song):
            if let artist = song.artist, !artist.isEmpty {
                return artist
            }
            return categoryTitle
        }
    }

    func progress(downloadProgress: [String: Double]) -> Double {
        guard totalCount > 0 else { return 1.0 }
        let currentFraction = currentSongID.flatMap { downloadProgress[$0] } ?? 0.0
        return min(1.0, (Double(completedCount) + currentFraction) / Double(totalCount))
    }
}
