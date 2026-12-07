import Foundation
import SwiftData
import NavidromeClient

@ModelActor
public actor SwiftDataOfflineRepository: OfflineRepository {

    func saveContext() throws {
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    public func saveTrack(_ song: SubsonicSong) async throws {
        _ = try findOrCreateTrack(from: song, isExplicitDownload: true)
        try saveContext()
    }

    public func removeTrack(id: String) async throws {
        let descriptor = FetchDescriptor<OfflineTrack>(predicate: #Predicate { $0.id == id })
        if let track = try modelContext.fetch(descriptor).first {
            modelContext.delete(track)
            try saveContext()
        }
    }

    public func fetchDownloadedTracks() async throws -> [SubsonicSong] {
        let descriptor = FetchDescriptor<OfflineTrack>(
            predicate: #Predicate { $0.isDownloaded },
            sortBy: [SortDescriptor(\.cachedAt, order: .reverse)]
        )
        let tracks = try modelContext.fetch(descriptor)
        return tracks.map { mapTrackToSong($0) }
    }

    public func fetchTrackCount() throws -> Int {
        try modelContext.fetchCount(FetchDescriptor<OfflineTrack>())
    }

    public func saveAlbumDetail(_ detail: AlbumDetail) async throws {
        let albumID = detail.id
        let descriptor = FetchDescriptor<OfflineAlbum>(predicate: #Predicate { $0.id == albumID })
        let existing = try modelContext.fetch(descriptor).first
        let album = existing ?? OfflineAlbum(
            id: detail.id,
            title: detail.name ?? "Untitled".localized
        )
        updateAlbumMetadata(album, from: detail)

        if existing == nil {
            modelContext.insert(album)
        }
        if let artistIdentifier = album.artistID ?? album.artistName {
            album.artist = try findOrCreateArtist(
                id: artistIdentifier,
                name: album.artistName ?? "Unknown Artist"
            )
        }

        if let songs = detail.song {
            let minimalTracks = songs.map { MinimalAlbumTrack(from: $0) }
            album.tracksSummaryData = try? JSONEncoder().encode(minimalTracks)
            try linkDownloadedTracks(songIDs: Set(songs.map(\.id)), to: album)
        }

        try saveContext()
    }

    public func fetchAlbumDetail(id: String) async throws -> AlbumDetail? {
        let descriptor = FetchDescriptor<OfflineAlbum>(predicate: #Predicate { $0.id == id })
        guard let album = try modelContext.fetch(descriptor).first else { return nil }

        let songs: [SubsonicSong]
        if let data = album.tracksSummaryData,
           let minimalTracks = try? JSONDecoder().decode([MinimalAlbumTrack].self, from: data) {
            let downloadedByID = try resolveAlbumDownloadedTracks(album: album, minimalTracks: minimalTracks)
            songs = minimalTracks.map { minimal in
                if let downloaded = downloadedByID[minimal.id] {
                    return mapTrackToSong(downloaded)
                }
                return minimal.toSubsonicSong(album: album)
            }
        } else {
            let tracksDesc = FetchDescriptor<OfflineTrack>(
                predicate: #Predicate { $0.albumID == id },
                sortBy: [
                    SortDescriptor(\.discNumber, order: .forward),
                    SortDescriptor(\.trackNumber, order: .forward)
                ]
            )
            let tracks = try modelContext.fetch(tracksDesc)
            songs = tracks.map { mapTrackToSong($0) }
        }

        return AlbumDetail(
            id: album.id,
            name: album.title,
            artist: album.artistName,
            artistId: album.artistID,
            coverArt: album.coverArt,
            songCount: album.songCount ?? songs.count,
            duration: album.duration,
            year: album.year,
            genre: album.genre,
            recordType: album.recordType,
            musicBrainzId: album.musicBrainzId,
            starred: album.starred,
            song: songs.isEmpty ? nil : songs
        )
    }

    public func fetchAlbums() async throws -> [SubsonicAlbum] {
        let desc = FetchDescriptor<OfflineAlbum>(
            sortBy: [SortDescriptor(\.title, order: .forward)]
        )
        let albums = try modelContext.fetch(desc)
        return albums.map { mapAlbumToSubsonic($0) }
    }

    public func fetchArtists() async throws -> [Artist] {
        let desc = FetchDescriptor<OfflineArtist>(
            sortBy: [SortDescriptor(\.name, order: .forward)]
        )
        let artists = try modelContext.fetch(desc)
        return artists.map { artist in
            Artist(
                id: artist.id,
                name: artist.name,
                albumCount: artist.albumCount ?? artist.albums.count,
                artistImageUrl: artist.artistImageUrl,
                starred: artist.starred
            )
        }
    }

    public func clearAll() async throws {
        try deleteAll(OfflinePlaylistEntry.self)
        try deleteAll(OfflinePlaylist.self)
        try deleteAll(OfflineTrack.self)
        try deleteAll(OfflineAlbum.self)
        try deleteAll(OfflineArtist.self)
        try saveContext()
    }

    private func deleteAll<T: PersistentModel>(_ type: T.Type) throws {
        for item in try modelContext.fetch(FetchDescriptor<T>()) {
            modelContext.delete(item)
        }
    }
}

extension SwiftDataOfflineRepository {
    @discardableResult
    private func findOrCreateTrack(
        from song: SubsonicSong,
        isExplicitDownload: Bool
    ) throws -> OfflineTrack {
        let songID = song.id
        let descriptor = FetchDescriptor<OfflineTrack>(predicate: #Predicate { $0.id == songID })
        let existing = try modelContext.fetch(descriptor).first
        let track = existing ?? OfflineTrack(id: song.id, title: song.title ?? "Untitled".localized)
        updateTrackMetadata(track, from: song)
        if isExplicitDownload {
            track.isDownloaded = true
        }

        if let albumIdentifier = song.albumId ?? song.parent {
            track.album = try findOrCreateAlbum(id: albumIdentifier, from: song)
        }

        let artistIdentifier = song.artistId ?? song.albumArtistId ?? song.artist ?? "Unknown"
        track.artist = try findOrCreateArtist(id: artistIdentifier, from: song)

        if existing == nil {
            modelContext.insert(track)
        }
        return track
    }

    private func findOrCreateAlbum(id: String, from song: SubsonicSong) throws -> OfflineAlbum {
        let artistIdentifier = song.albumArtistId ?? song.artistId ?? song.albumArtist ?? song.artist ?? "Unknown"
        let artistName = song.albumArtist ?? song.artist ?? "Unknown Artist"

        let descriptor = FetchDescriptor<OfflineAlbum>(predicate: #Predicate { $0.id == id })
        if let existing = try modelContext.fetch(descriptor).first {
            if existing.artist == nil {
                existing.artist = try findOrCreateArtist(id: artistIdentifier, name: artistName)
            }
            return existing
        }
        let album = OfflineAlbum(id: id, title: song.album ?? "Unknown Album".localized)
        album.artistName = song.albumArtist ?? song.artist
        album.artistID = song.albumArtistId ?? song.artistId
        album.coverArt = song.coverArt
        album.year = song.year
        album.genre = song.genre
        modelContext.insert(album)
        album.artist = try findOrCreateArtist(id: artistIdentifier, name: artistName)
        return album
    }

    private func findOrCreateArtist(id: String, from song: SubsonicSong) throws -> OfflineArtist {
        let artistName = song.artist ?? song.albumArtist ?? "Unknown Artist"
        return try findOrCreateArtist(id: id, name: artistName)
    }

    private func findOrCreateArtist(id: String, name: String) throws -> OfflineArtist {
        let descriptor = FetchDescriptor<OfflineArtist>(predicate: #Predicate { $0.id == id })
        if let existing = try modelContext.fetch(descriptor).first {
            return existing
        }
        let artist = OfflineArtist(id: id, name: name)
        artist.artistImageUrl = nil
        modelContext.insert(artist)
        return artist
    }

    private func updateTrackMetadata(_ track: OfflineTrack, from song: SubsonicSong) {
        track.title = song.title ?? "Untitled".localized
        track.albumTitle = song.album
        track.artistName = song.artist
        track.albumArtistName = song.albumArtist
        track.trackNumber = song.track
        track.discNumber = song.discNumber
        track.year = song.year
        track.genre = song.genre
        track.coverArt = song.coverArt
        track.size = song.size
        track.contentType = song.contentType
        track.suffix = song.suffix
        track.duration = song.duration
        track.bitRate = song.bitRate
        track.path = song.path
        track.playCount = song.playCount
        track.starred = song.starred
        track.userRating = song.userRating
        track.averageRating = song.averageRating
        track.albumID = song.albumId ?? song.parent
        track.artistID = song.artistId
        track.albumArtistID = song.albumArtistId
        track.musicBrainzId = song.musicBrainzId
    }

    private func updateAlbumMetadata(_ album: OfflineAlbum, from detail: AlbumDetail) {
        album.title = detail.name ?? album.title
        album.artistName = detail.artist ?? album.artistName
        album.artistID = detail.artistId ?? album.artistID
        album.coverArt = detail.coverArt ?? album.coverArt
        album.songCount = detail.songCount ?? album.songCount
        album.duration = detail.duration ?? album.duration
        album.year = detail.year ?? album.year
        album.genre = detail.genre ?? album.genre
        album.starred = detail.starred
        album.recordType = detail.recordType ?? album.recordType
        album.musicBrainzId = detail.musicBrainzId ?? album.musicBrainzId
        album.updatedAt = Date()
    }

    func mapTrackToSong(_ track: OfflineTrack) -> SubsonicSong {
        SubsonicSong(
            id: track.id,
            parent: track.albumID,
            title: track.title,
            album: track.albumTitle,
            artist: track.artistName,
            track: track.trackNumber,
            year: track.year,
            genre: track.genre,
            coverArt: track.coverArt,
            size: track.size,
            contentType: track.contentType,
            suffix: track.suffix,
            duration: track.duration,
            bitRate: track.bitRate,
            path: track.path,
            playCount: track.playCount,
            discNumber: track.discNumber,
            starred: track.starred,
            userRating: track.userRating,
            averageRating: track.averageRating,
            albumId: track.albumID,
            artistId: track.artistID,
            albumArtist: track.albumArtistName,
            albumArtistId: track.albumArtistID,
            musicBrainzId: track.musicBrainzId
        )
    }

    private func mapAlbumToSubsonic(_ album: OfflineAlbum) -> SubsonicAlbum {
        SubsonicAlbum(
            id: album.id,
            title: album.title,
            album: album.title,
            name: album.title,
            artist: album.artistName,
            artistId: album.artistID,
            coverArt: album.coverArt,
            songCount: album.songCount,
            duration: album.duration,
            year: album.year,
            genre: album.genre,
            starred: album.starred,
            recordType: album.recordType,
            musicBrainzId: album.musicBrainzId
        )
    }

    func fetchDownloadedTracks(matchingIDs songIDs: Set<String>) throws -> [OfflineTrack] {
        guard !songIDs.isEmpty else { return [] }
        let allIDs = Array(songIDs)
        let chunkSize = 400
        var result: [OfflineTrack] = []
        var start = 0
        while start < allIDs.count {
            let end = min(start + chunkSize, allIDs.count)
            let batch = Array(allIDs[start..<end])
            let desc = FetchDescriptor<OfflineTrack>(
                predicate: #Predicate { $0.isDownloaded && batch.contains($0.id) }
            )
            result.append(contentsOf: try modelContext.fetch(desc))
            start = end
        }
        return result
    }

    private func linkDownloadedTracks(songIDs: Set<String>, to album: OfflineAlbum) throws {
        guard !songIDs.isEmpty else { return }
        let tracks = (try? fetchDownloadedTracks(matchingIDs: songIDs)) ?? []
        for track in tracks {
            track.album = album
            if track.albumID == nil { track.albumID = album.id }
        }
    }

    private func resolveAlbumDownloadedTracks(
        album: OfflineAlbum,
        minimalTracks: [MinimalAlbumTrack]
    ) throws -> [String: OfflineTrack] {
        var downloadedByID: [String: OfflineTrack] = [:]
        for track in album.tracks where track.isDownloaded {
            downloadedByID[track.id] = track
        }
        let missingIDs = Set(minimalTracks.map(\.id)).subtracting(downloadedByID.keys)
        guard !missingIDs.isEmpty else { return downloadedByID }

        let tracks = (try? fetchDownloadedTracks(matchingIDs: missingIDs)) ?? []
        for track in tracks {
            downloadedByID[track.id] = track
        }
        return downloadedByID
    }
}
