import Foundation

public extension SubsonicClient {

    func ping() async throws {
        _ = try await requestEnvelope(endpoint: "ping")
    }

    func pingProbe(timeout: TimeInterval = 5) async throws {
        _ = try await requestEnvelope(
            endpoint: "ping",
            maxAttempts: 1,
            timeout: timeout,
            bypassCircuitBreaker: true
        )
    }

    func getOpenSubsonicExtensions() async throws -> [OpenSubsonicExtension] {
        let envelope = try await requestEnvelope(endpoint: "getOpenSubsonicExtensions")
        let exts = envelope.openSubsonicExtensions ?? []
        self.setOpenSubsonicExtensions(exts)
        return exts
    }

    func getArtists() async throws -> [ArtistIndex] {
        let envelope = try await requestEnvelope(endpoint: "getArtists")
        return envelope.artists?.index ?? []
    }

    func getArtist(id: String) async throws -> ArtistDetail {
        let params = [URLQueryItem(name: "id", value: id)]
        guard let artist = try await requestEnvelope(endpoint: "getArtist", params: params).artist else {
            throw SubsonicError.server(code: 70, message: "Artist not found")
        }
        return artist
    }

    func getArtistInfo(id: String) async throws -> ArtistInfoPayload? {
        let params = [URLQueryItem(name: "id", value: id)]
        let envelope = try await requestEnvelope(endpoint: "getArtistInfo2", params: params)
        return envelope.artistInfo2 ?? envelope.artistInfo
    }

    func getTopSongs(artist: String? = nil, artistId: String? = nil, count: Int = 50) async throws -> [SubsonicSong] {
        var params: [URLQueryItem] = [URLQueryItem(name: "count", value: String(count))]
        if let artistId, !artistId.isEmpty {
            params.append(URLQueryItem(name: "id", value: artistId))
        }
        if let artist, !artist.isEmpty {
            params.append(URLQueryItem(name: "artist", value: artist))
        }
        let envelope = try await requestEnvelope(endpoint: "getTopSongs", params: params)
        return envelope.topSongs?.song ?? []
    }

    func getSimilarSongs2(id: String, count: Int = 50) async throws -> [SubsonicSong] {
        let params = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "count", value: String(count))
        ]
        let envelope = try await requestEnvelope(endpoint: "getSimilarSongs2", params: params)
        return envelope.similarSongs2?.song ?? envelope.similarSongs?.song ?? []
    }

    func getSong(id: String) async throws -> SubsonicSong {
        let params = [URLQueryItem(name: "id", value: id)]
        guard let song = try await requestEnvelope(endpoint: "getSong", params: params).song else {
            throw SubsonicError.server(code: 70, message: "Song not found")
        }
        return song
    }

    func getAlbum(id: String) async throws -> AlbumDetail {
        let params = [URLQueryItem(name: "id", value: id)]
        guard let album = try await requestEnvelope(endpoint: "getAlbum", params: params).album else {
            throw SubsonicError.server(code: 70, message: "Album not found")
        }
        return album
    }

    func getAlbumList2(type: AlbumListType, size: Int = 100, offset: Int = 0,
                       musicFolderId: String? = nil) async throws -> [SubsonicAlbum] {
        var params = [
            URLQueryItem(name: "type", value: type.rawValue),
            URLQueryItem(name: "size", value: String(size)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        if let musicFolderId {
            params.append(URLQueryItem(name: "musicFolderId", value: musicFolderId))
        }
        return try await requestEnvelope(endpoint: "getAlbumList2", params: params).albumList2?.album ?? []
    }

    func getSongsByGenre(genre: String, count: Int = 50, offset: Int = 0) async throws -> [SubsonicSong] {
        let params = [
            URLQueryItem(name: "genre", value: genre),
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        return try await requestEnvelope(endpoint: "getSongsByGenre", params: params).songsByGenre?.song ?? []
    }

    func getGenres() async throws -> [Genre] {
        let genres = try await requestEnvelope(endpoint: "getGenres").genres?.genre ?? []
        return genres.sorted {
            let lhsCount = $0.songCount ?? 0
            let rhsCount = $1.songCount ?? 0
            if lhsCount != rhsCount { return lhsCount > rhsCount }
            return ($0.value ?? "").localizedCaseInsensitiveCompare($1.value ?? "") == .orderedAscending
        }
    }

    func search3(query: String, artistCount: Int = 20, albumCount: Int = 20,
                 songCount: Int = 50, songOffset: Int = 0) async throws -> (artists: [Artist], albums: [SubsonicAlbum], songs: [SubsonicSong]) {
        var params = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "artistCount", value: String(artistCount)),
            URLQueryItem(name: "albumCount", value: String(albumCount)),
            URLQueryItem(name: "songCount", value: String(songCount)),
        ]
        if songOffset > 0 {
            params.append(URLQueryItem(name: "songOffset", value: String(songOffset)))
        }
        let payload = try await requestEnvelope(endpoint: "search3", params: params).searchResult3
        return (payload?.artist ?? [], payload?.album ?? [], payload?.song ?? [])
    }

    func getStarred2() async throws -> (artists: [Artist], albums: [SubsonicAlbum], songs: [SubsonicSong]) {
        let payload = try await requestEnvelope(endpoint: "getStarred2").starred2
        return (payload?.artist ?? [], payload?.album ?? [], payload?.song ?? [])
    }

    func star(songIds: [String] = [], albumIds: [String] = [], artistIds: [String] = []) async throws {
        try await setStarred(true, songIds: songIds, albumIds: albumIds, artistIds: artistIds)
    }

    func unstar(songIds: [String] = [], albumIds: [String] = [], artistIds: [String] = []) async throws {
        try await setStarred(false, songIds: songIds, albumIds: albumIds, artistIds: artistIds)
    }

    private func setStarred(_ starred: Bool, songIds: [String], albumIds: [String], artistIds: [String]) async throws {
        var params: [URLQueryItem] = []
        songIds.forEach { params.append(URLQueryItem(name: "id", value: $0)) }
        albumIds.forEach { params.append(URLQueryItem(name: "albumId", value: $0)) }
        artistIds.forEach { params.append(URLQueryItem(name: "artistId", value: $0)) }
        try await requestFormOrGetEnvelope(endpoint: starred ? "star" : "unstar", params: params)
    }

    func setRating(_ rating: Int, id: String) async throws {
        guard (0...5).contains(rating) else { return }
        let params = [
            URLQueryItem(name: "rating", value: String(rating)),
            URLQueryItem(name: "id", value: id),
        ]
        _ = try await requestEnvelope(endpoint: "setRating", params: params)
    }

    func scrobble(id: String, time: Date? = nil, submission: Bool = true) async throws {
        var params = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "submission", value: submission ? "true" : "false"),
        ]
        if let time {
            let millis = (time.timeIntervalSince1970 * 1000).rounded()
            if millis.isFinite {
                let clamped = max(0, min(millis, Double(Int64.max)))
                params.append(URLQueryItem(name: "time", value: String(Int64(clamped))))
            }
        }
        _ = try await requestEnvelope(endpoint: "scrobble", params: params, maxAttempts: 1)
    }

    func getPlaylists() async throws -> [PlaylistSummary] {
        try await requestEnvelope(endpoint: "getPlaylists").playlists?.playlist ?? []
    }

    func getPlaylist(id: String) async throws -> PlaylistDetail? {
        try await requestEnvelope(
            endpoint: "getPlaylist",
            params: [URLQueryItem(name: "id", value: id)]
        ).playlist
    }

    func getPlaylistChunked(id: String, chunkSize: Int = 200) -> AsyncThrowingStream<PlaylistChunk, Error> {
        AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task {
                do {
                    let data = try await requestData(
                        endpoint: "getPlaylist",
                        params: [URLQueryItem(name: "id", value: id)],
                        reportSuccess: false)
                    let envelope = try decodeAndReportEnvelope(from: data)
                    guard let playlist = envelope.playlist else {
                        continuation.finish()
                        return
                    }
                    let header = PlaylistDetail(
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
                        validUntil: playlist.validUntil)
                    continuation.yield(.header(header))

                    let allEntries = playlist.entry ?? []
                    let safeChunkSize = max(1, chunkSize)
                    var offset = 0
                    while offset < allEntries.count {
                        try Task.checkCancellation()
                        let end = min(offset + safeChunkSize, allEntries.count)
                        let slice = Array(allEntries[offset..<end])
                        continuation.yield(.songs(slice))
                        offset = end
                        await Task.yield()
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    @discardableResult
    func createPlaylist(name: String, songIds: [String] = []) async throws -> PlaylistDetail {
        var params = [URLQueryItem(name: "name", value: name)]
        songIds.forEach { params.append(URLQueryItem(name: "songId", value: $0)) }
        let envelope = try await requestFormOrGetEnvelope(endpoint: "createPlaylist", params: params)
        guard let playlist = envelope.playlist else {
            throw SubsonicError.server(code: 0, message: "Playlist was not returned")
        }
        return playlist
    }

    func updatePlaylist(id: String, name: String? = nil, comment: String? = nil,
                        isPublic: Bool? = nil, addSongIds: [String] = [],
                        removeIndexes: [Int] = []) async throws {
        var params = [URLQueryItem(name: "playlistId", value: id)]
        if let name { params.append(URLQueryItem(name: "name", value: name)) }
        if let comment { params.append(URLQueryItem(name: "comment", value: comment)) }
        if let isPublic { params.append(URLQueryItem(name: "public", value: isPublic ? "true" : "false")) }
        addSongIds.forEach { params.append(URLQueryItem(name: "songIdToAdd", value: $0)) }
        removeIndexes.forEach { params.append(URLQueryItem(name: "songIndexToRemove", value: String($0))) }
        try await requestFormOrGetEnvelope(endpoint: "updatePlaylist", params: params)
    }

    func deletePlaylist(id: String) async throws {
        let params = [URLQueryItem(name: "id", value: id)]
        _ = try await requestEnvelope(endpoint: "deletePlaylist", params: params, maxAttempts: 1)
    }

    func getLyricsBySongId(id: String, enhanced: Bool? = nil) async throws -> [LyricsEntry] {
        var params = [URLQueryItem(name: "id", value: id)]
        let sendEnhanced = enhanced ?? supportsExtension("songLyrics", version: 2)
        if sendEnhanced {
            params.append(URLQueryItem(name: "enhanced", value: "true"))
        }
        let list = try await requestEnvelope(endpoint: "getLyricsBySongId", params: params).lyricsList
        let entries = list?.structuredLyrics ?? list?.lyrics ?? []
        return entries
    }

    func getLyrics(artist: String, title: String) async throws -> LyricsResult? {
        let params = [
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "title", value: title),
        ]
        return try await requestEnvelope(endpoint: "getLyrics", params: params).lyrics
    }

    func savePlayQueue(songIds: [String], currentId: String? = nil, position: Double? = nil) async throws {
        var params: [URLQueryItem] = songIds.map { URLQueryItem(name: "id", value: $0) }
        if let currentId { params.append(URLQueryItem(name: "current", value: currentId)) }
        if let position, position.isFinite {
            let clamped = max(0, min(position, Double(Int64.max)))
            params.append(URLQueryItem(name: "position", value: String(Int64(clamped))))
        }
        try await requestFormOrGetEnvelope(endpoint: "savePlayQueue", params: params)
    }

    func getPlayQueue() async throws -> PlayQueuePayload? {
        try await requestEnvelope(endpoint: "getPlayQueue").playQueue
    }

    func coverArtURL(id: String, size: Int? = nil) -> URL? {
        var params = [URLQueryItem(name: "id", value: id)]
        if let size, size > 0 { params.append(URLQueryItem(name: "size", value: String(size))) }
        return try? buildURL(endpoint: "getCoverArt", params: params, json: false)
    }

    func streamURL(songId: String, maxBitRate: Int = 0, format: String? = nil,
                   estimateContentLength: Bool = true) -> URL? {
        var params = [URLQueryItem(name: "id", value: songId)]
        if maxBitRate > 0 {
            params.append(URLQueryItem(name: "maxBitRate", value: String(maxBitRate)))
        }
        if let format {
            params.append(URLQueryItem(name: "format", value: format))
        }
        if estimateContentLength {
            params.append(URLQueryItem(name: "estimateContentLength", value: "true"))
        }
        return try? buildURL(endpoint: "stream", params: params, json: false)
    }

    func downloadURL(songId: String, maxBitRate: Int = 0, format: String? = nil) -> URL? {
        var params = [URLQueryItem(name: "id", value: songId)]
        if maxBitRate > 0 {
            params.append(URLQueryItem(name: "maxBitRate", value: String(maxBitRate)))
        }
        if let format {
            params.append(URLQueryItem(name: "format", value: format))
        }
        return try? buildURL(endpoint: "download", params: params, json: false)
    }

    func getAlbumInfo2(id: String) async throws -> AlbumInfoPayload? {
        let params = [URLQueryItem(name: "id", value: id)]
        return try await requestEnvelope(endpoint: "getAlbumInfo2", params: params).albumInfo
    }

    func getScanStatus() async throws -> ScanStatus {
        let envelope = try await requestEnvelope(endpoint: "getScanStatus")
        guard let status = envelope.scanStatus else {
            throw SubsonicError.server(code: 0, message: "Missing scanStatus")
        }
        return status
    }

    @discardableResult
    func startScan() async throws -> ScanStatus {
        let envelope = try await requestEnvelope(endpoint: "startScan", maxAttempts: 1)
        guard let status = envelope.scanStatus else {
            throw SubsonicError.server(code: 0, message: "Missing scanStatus")
        }
        return status
    }

    func getShares() async throws -> [SubsonicShare] {
        let envelope = try await requestEnvelope(endpoint: "getShares")
        return envelope.shares?.share ?? []
    }

    func deleteShare(id: String) async throws {
        let params = [URLQueryItem(name: "id", value: id)]
        _ = try await requestEnvelope(endpoint: "deleteShare", params: params, maxAttempts: 1)
    }
}

public enum AlbumListType: String, CaseIterable, Codable, Sendable {
    case random
    case newest
    case highest
    case frequent
    case recent
    case starred
    case alphabeticalByName
    case alphabeticalByArtist
    case byYear
    case byGenre
}