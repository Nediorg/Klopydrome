import Foundation
import NavidromeClient

struct OfflineMigration {
    static func migrateIfNeeded(cacheRoot: URL, repository: any OfflineRepository) async {
        let songsURL = cacheRoot.appendingPathComponent("offline-songs.json")
        let snapshotURL = cacheRoot.appendingPathComponent("offline-library.json")

        let fileManager = FileManager.default
        let hasSongs = fileManager.fileExists(atPath: songsURL.path)
        let hasSnapshot = fileManager.fileExists(atPath: snapshotURL.path)

        guard hasSongs || hasSnapshot else { return }

        if hasSongs {
            await migrateSongs(at: songsURL, repository: repository, fileManager: fileManager)
        }
        if hasSnapshot {
            await migrateSnapshot(at: snapshotURL, repository: repository, fileManager: fileManager)
        }
    }

    private static func migrateSongs(
        at url: URL,
        repository: any OfflineRepository,
        fileManager: FileManager
    ) async {
        do {
            let songData = try Data(contentsOf: url)
            let songs = try JSONDecoder().decode([SubsonicSong].self, from: songData)
            for song in songs {
                try await repository.saveTrack(song)
            }
            try? fileManager.removeItem(at: url)
        } catch is DecodingError {
            quarantineFile(at: url, fileManager: fileManager)
        } catch {
            return
        }
    }

    private static func migrateSnapshot(
        at url: URL,
        repository: any OfflineRepository,
        fileManager: FileManager
    ) async {
        do {
            let snapData = try Data(contentsOf: url)
            let snapshot = try JSONDecoder().decode(LegacyOfflineLibrarySnapshot.self, from: snapData)
            if !snapshot.playlists.isEmpty {
                try await repository.savePlaylists(snapshot.playlists)
            }
            for (_, detail) in snapshot.albumDetails {
                try await repository.saveAlbumDetail(detail)
            }
            for (_, detail) in snapshot.playlistDetails {
                try await repository.savePlaylistDetail(detail)
            }
            try? fileManager.removeItem(at: url)
        } catch is DecodingError {
            quarantineFile(at: url, fileManager: fileManager)
        } catch {
            return
        }
    }

    static func quarantineFile(at url: URL, fileManager: FileManager = .default) {
        let stamp = Int(Date().timeIntervalSince1970)
        let target = URL(fileURLWithPath: "\(url.path).corrupt-\(stamp)")
        try? fileManager.moveItem(at: url, to: target)
    }
}

struct LegacyOfflineLibrarySnapshot: Codable {
    var albums: [SubsonicAlbum] = []
    var playlists: [PlaylistSummary] = []
    var albumDetails: [String: AlbumDetail] = [:]
    var playlistDetails: [String: PlaylistDetail] = [:]
}
