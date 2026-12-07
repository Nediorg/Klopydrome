import Foundation
import SwiftData
import NavidromeClient

extension SwiftDataOfflineRepository {

    public func fetchPlaylistEntries(playlistID: String) throws -> [(trackID: String?, isTrackLinked: Bool)] {
        let desc = FetchDescriptor<OfflinePlaylist>(predicate: #Predicate { $0.id == playlistID })
        guard let playlist = try modelContext.fetch(desc).first else { return [] }
        return playlist.entries.sorted { $0.index < $1.index }.map {
            ($0.trackID, $0.track != nil)
        }
    }

    public func savePlaylists(_ playlists: [PlaylistSummary]) async throws {
        let existing = try modelContext.fetch(FetchDescriptor<OfflinePlaylist>())
        let existingByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for playlist in playlists {
            if let model = existingByID[playlist.id] {
                updatePlaylistMetadata(model, from: playlist)
            } else {
                let model = OfflinePlaylist(
                    id: playlist.id,
                    name: playlist.name ?? "Untitled".localized
                )
                updatePlaylistMetadata(model, from: playlist)
                modelContext.insert(model)
            }
        }
        try saveContext()
    }

    public func removePlaylist(id: String) async throws {
        let desc = FetchDescriptor<OfflinePlaylist>(predicate: #Predicate { $0.id == id })
        if let playlist = try modelContext.fetch(desc).first {
            for entry in playlist.entries {
                modelContext.delete(entry)
            }
            playlist.entries.removeAll()
            modelContext.delete(playlist)
            try saveContext()
        }
    }

    public func savePlaylistDetail(_ detail: PlaylistDetail) async throws {
        let playlistID = detail.id
        let desc = FetchDescriptor<OfflinePlaylist>(predicate: #Predicate { $0.id == playlistID })
        let existingPlaylist = try modelContext.fetch(desc).first
        let playlist = existingPlaylist ?? OfflinePlaylist(
            id: detail.id,
            name: detail.name ?? "Untitled".localized
        )
        updatePlaylistMetadata(playlist, from: detail.summary)
        if existingPlaylist == nil {
            modelContext.insert(playlist)
        }

        let existingEntriesByID = Dictionary(
            playlist.entries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var retainedEntryIDs = Set<String>()

        if let songs = detail.entry {
            playlist.tracksSummaryData = try? JSONEncoder().encode(songs)
            let downloadedByID = try resolvePlaylistDownloadedTracks(for: Set(songs.map(\.id)))

            for (index, song) in songs.enumerated() {
                guard let track = downloadedByID[song.id] else { continue }
                let entryID = "\(detail.id)_\(index)"
                retainedEntryIDs.insert(entryID)
                let entry = existingEntriesByID[entryID] ?? OfflinePlaylistEntry(id: entryID, index: index)
                entry.index = index
                entry.playlist = playlist
                entry.trackID = song.id
                entry.fallbackTitle = song.title
                entry.fallbackDuration = song.duration
                entry.fallbackArtist = song.artist ?? song.albumArtist
                entry.fallbackAlbum = song.album
                entry.fallbackCoverArt = song.coverArt
                entry.fallbackTrackNumber = song.track
                entry.fallbackDiscNumber = song.discNumber
                entry.fallbackYear = song.year
                entry.fallbackGenre = song.genre
                entry.track = track

                if existingEntriesByID[entryID] == nil {
                    modelContext.insert(entry)
                }
            }
        } else {
            playlist.tracksSummaryData = nil
        }

        for entry in playlist.entries where !retainedEntryIDs.contains(entry.id) {
            modelContext.delete(entry)
        }
        playlist.entries.removeAll { !retainedEntryIDs.contains($0.id) }

        try saveContext()
    }

    public func fetchPlaylistDetail(id: String) async throws -> PlaylistDetail? {
        let desc = FetchDescriptor<OfflinePlaylist>(predicate: #Predicate { $0.id == id })
        guard let playlist = try modelContext.fetch(desc).first else { return nil }

        let songs = try reconstructPlaylistSongs(for: playlist)

        return PlaylistDetail(
            id: playlist.id,
            name: playlist.name,
            comment: playlist.comment,
            owner: playlist.owner,
            coverArt: playlist.coverArt,
            songCount: playlist.songCount ?? songs.count,
            duration: playlist.duration,
            created: playlist.created,
            changed: playlist.changed,
            isPublic: playlist.isPublic,
            isReadonly: playlist.isReadonly,
            validUntil: playlist.validUntil,
            entry: songs
        )
    }

    private func reconstructPlaylistSongs(for playlist: OfflinePlaylist) throws -> [SubsonicSong] {
        var downloadedByID: [String: OfflineTrack] = [:]
        for entry in playlist.entries {
            if let track = entry.track, track.isDownloaded {
                downloadedByID[track.id] = track
            }
        }

        func populateMissing(from neededIDs: Set<String>) throws {
            let missingIDs = neededIDs.subtracting(downloadedByID.keys)
            guard !missingIDs.isEmpty else { return }
            let resolved = try resolvePlaylistDownloadedTracks(for: missingIDs)
            for (id, track) in resolved {
                downloadedByID[id] = track
            }
        }

        if let data = playlist.tracksSummaryData,
           let summarySongs = try? JSONDecoder().decode([SubsonicSong].self, from: data) {
            try populateMissing(from: Set(summarySongs.map(\.id)))
            return summarySongs.map { song in
                if let downloaded = downloadedByID[song.id] {
                    return mapTrackToSong(downloaded)
                }
                return song
            }
        }

        let unlinkedIDs = playlist.entries
            .filter { $0.track == nil || !$0.track!.isDownloaded }
            .compactMap(\.trackID)
        try populateMissing(from: Set(unlinkedIDs))

        let sortedEntries = playlist.entries.sorted { $0.index < $1.index }
        return sortedEntries.map { mapEntryToSong($0, downloadedByID: downloadedByID) }
    }

    private func resolvePlaylistDownloadedTracks(for songIDs: Set<String>) throws -> [String: OfflineTrack] {
        guard !songIDs.isEmpty else { return [:] }
        var downloadedByID: [String: OfflineTrack] = [:]
        let tracks = (try? fetchDownloadedTracks(matchingIDs: songIDs)) ?? []
        for track in tracks {
            downloadedByID[track.id] = track
        }
        return downloadedByID
    }

    private func mapEntryToSong(
        _ entry: OfflinePlaylistEntry,
        downloadedByID: [String: OfflineTrack]
    ) -> SubsonicSong {
        let downloadedTrack: OfflineTrack? = {
            if let track = entry.track, track.isDownloaded {
                return track
            }
            if let trackID = entry.trackID, let downloaded = downloadedByID[trackID] {
                return downloaded
            }
            return nil
        }()

        if let downloadedTrack {
            return mapTrackToSong(downloadedTrack)
        }
        return SubsonicSong(
            id: entry.trackID ?? entry.id,
            title: entry.fallbackTitle ?? "Unknown Track".localized,
            album: entry.fallbackAlbum,
            artist: entry.fallbackArtist,
            track: entry.fallbackTrackNumber,
            year: entry.fallbackYear,
            genre: entry.fallbackGenre,
            coverArt: entry.fallbackCoverArt,
            duration: entry.fallbackDuration,
            discNumber: entry.fallbackDiscNumber
        )
    }

    public func fetchPlaylists() async throws -> [PlaylistSummary] {
        let desc = FetchDescriptor<OfflinePlaylist>(
            sortBy: [SortDescriptor(\.name, order: .forward)]
        )
        let playlists = try modelContext.fetch(desc)
        return playlists.map { mapPlaylistToSummary($0) }
    }

    private struct TrackIDOnly: Decodable {
        let id: String
    }

    public func fetchPlaylists(
        matchingDownloadedTrackIDs downloadedIDs: Set<String>
    ) async throws -> [PlaylistSummary] {
        guard !downloadedIDs.isEmpty else { return [] }
        let desc = FetchDescriptor<OfflinePlaylist>(
            sortBy: [SortDescriptor(\.name, order: .forward)]
        )
        let playlists = try modelContext.fetch(desc)
        let decoder = JSONDecoder()
        return playlists.compactMap { playlist in
            let entryMatch = playlist.entries.contains { entry in
                guard let id = entry.trackID ?? entry.track?.id else { return false }
                return downloadedIDs.contains(id)
            }
            if entryMatch {
                return mapPlaylistToSummary(playlist)
            }
            if let data = playlist.tracksSummaryData,
               let summaryIDs = try? decoder.decode([TrackIDOnly].self, from: data),
               summaryIDs.contains(where: { downloadedIDs.contains($0.id) }) {
                return mapPlaylistToSummary(playlist)
            }
            return nil
        }
    }

    private func updatePlaylistMetadata(_ model: OfflinePlaylist, from summary: PlaylistSummary) {
        model.name = summary.name ?? model.name
        model.comment = summary.comment
        model.owner = summary.owner ?? model.owner
        model.coverArt = summary.coverArt ?? model.coverArt
        model.songCount = summary.songCount ?? model.songCount
        model.duration = summary.duration ?? model.duration
        model.created = summary.created ?? model.created
        model.changed = summary.changed ?? model.changed
        model.isPublic = summary.isPublic ?? model.isPublic
        model.isReadonly = summary.isReadonly ?? model.isReadonly
        model.validUntil = summary.validUntil
        model.updatedAt = Date()
    }

    func mapPlaylistToSummary(_ playlist: OfflinePlaylist) -> PlaylistSummary {
        PlaylistSummary(
            id: playlist.id,
            name: playlist.name,
            comment: playlist.comment,
            owner: playlist.owner,
            coverArt: playlist.coverArt,
            songCount: playlist.songCount,
            duration: playlist.duration,
            created: playlist.created,
            changed: playlist.changed,
            isPublic: playlist.isPublic,
            isReadonly: playlist.isReadonly,
            validUntil: playlist.validUntil
        )
    }
}
