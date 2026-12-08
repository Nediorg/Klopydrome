import XCTest
import NavidromeClient
@testable import Klopydrome

final class CachePerformanceTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("klopydrome-cache-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @MainActor
    func testIsCachedMatchesLosslessAndLossyIDs() async throws {
        let app = AppState()
        let cache = CacheManager(rootURL: tempDir)
        app.cache = cache
        app.cachedStreamKeysSeeded = true

        let normalSong = SubsonicSong(id: "track-abc-123", title: "Normal", suffix: "flac")
        let lossySong = SubsonicSong(id: "track/with spaces", title: "Lossy", suffix: "mp3")
        let missingSong = SubsonicSong(id: "track-missing-999", title: "Missing", suffix: "mp3")

        let normalKey = CacheManager.streamKey(songId: normalSong.id, suffix: "flac")
        let lossyKey = CacheManager.streamKey(songId: lossySong.id, suffix: "mp3")
        app.cachedStreamKeys = [
            cache.fileURL(for: .streams, key: normalKey).lastPathComponent,
            cache.fileURL(for: .streams, key: lossyKey).lastPathComponent
        ]

        XCTAssertTrue(app.isCached(normalSong))
        XCTAssertTrue(app.isCached(lossySong))
        XCTAssertFalse(app.isCached(missingSong))
    }

    @MainActor
    func testSongsCacheCompressesWithLZFSE() async throws {
        let app = AppState()
        let cache = CacheManager(rootURL: tempDir)
        app.cache = cache
        let song = SubsonicSong(id: "s1", title: "Song")
        app.library.songs = [song]

        await app.persistSongsToDisk()

        let compressedURL = cache.fileURL(for: .metadata, key: "library_tab_songs.lzfse")
        let legacyURL = cache.fileURL(for: .metadata, key: "library_tab_songs")
        XCTAssertTrue(FileManager.default.fileExists(atPath: compressedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        let compressed = try Data(contentsOf: compressedURL)
        let decoded = try JSONDecoder().decode(
            [SubsonicSong].self,
            from: (compressed as NSData).decompressed(using: .lzfse) as Data
        )
        XCTAssertEqual(decoded.map(\.id), [song.id])

        app.library.songs = []
        app.library.songsLoaded = false
        await app.restoreCachedSongsIfNeeded()
        XCTAssertEqual(app.library.songs.map(\.id), [song.id])
    }

    @MainActor
    func testCorruptCompressedSongsCacheFallsBackToLegacy() async throws {
        let app = AppState()
        let cache = CacheManager(rootURL: tempDir)
        app.cache = cache
        let song = SubsonicSong(id: "s1", title: "Song")
        _ = try await cache.write(data: JSONEncoder().encode([song]), to: .metadata, key: "library_tab_songs")
        _ = try await cache.write(data: Data("corrupt".utf8), to: .metadata, key: "library_tab_songs.lzfse")

        await app.restoreCachedSongsIfNeeded()

        XCTAssertEqual(app.library.songs.map(\.id), [song.id])
    }

    @MainActor
    func testApplyCacheLimitsResyncsCachedStreamKeysAfterEviction() async throws {
        let app = AppState()
        let cache = CacheManager(rootURL: tempDir)
        app.cache = cache

        let song = SubsonicSong(id: "evict-me", title: "Big Track", suffix: "mp3")
        let key = CacheManager.streamKey(songId: song.id, suffix: "mp3")
        var payload = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        payload.append(Data(repeating: 0xAB, count: 8192))
        _ = try await cache.write(data: payload, to: .streams, key: key)

        await app.seedCachedStreamKeys()
        XCTAssertTrue(app.isCached(song))

        app.serverConfig.streamCacheLimitBytes = 1024
        app.serverConfig.totalCacheLimitBytes = 1024
        await app.applyCacheLimits()

        XCTAssertFalse(app.isCached(song))
    }

    @MainActor
    func testQuickLookCoverDoesNotEagerlyWriteTempFileOnAssign() throws {
        let coverID = "ql-lazy-\(UUID().uuidString)"
        let safeName = "cover-\(CacheManager.coverKey(coverArt: coverID, size: 1000)).jpg"
        let tempURL = CoverArtStore.tempCoversDirectory.appendingPathComponent(safeName)
        try? FileManager.default.removeItem(at: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let view = QuickLookCover.NSQuickLookView()
        view.coverArt = coverID

        XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path))
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: CoverArtStore.tempCoversDirectory.path)) ?? []
        XCTAssertFalse(existing.contains { $0.contains(coverID) })
    }

    func testSwiftDataTargetedDownloadLinkingAndPlaylistMatching() async throws {
        let repo = try await SwiftDataOfflineRepository.makeInMemoryAsync()
        let song1 = SubsonicSong(id: "s1", title: "One", album: "Alb", artist: "Art", albumId: "a1")
        let song2 = SubsonicSong(id: "s2", title: "Two", album: "Alb", artist: "Art", albumId: "a1")
        try await repo.saveTrack(song1)

        let playlist = PlaylistDetail(id: "p1", name: "My List", songCount: 2, entry: [song1, song2])
        try await repo.savePlaylistDetail(playlist)

        let matched = try await repo.fetchPlaylists(matchingDownloadedTrackIDs: ["s1"])
        XCTAssertEqual(matched.map(\.id), ["p1"])

        let unmatched = try await repo.fetchPlaylists(matchingDownloadedTrackIDs: ["other"])
        XCTAssertTrue(unmatched.isEmpty)

        try await repo.clearAll()
        let afterClear = try await repo.fetchDownloadedTracks()
        XCTAssertTrue(afterClear.isEmpty)
    }
}
