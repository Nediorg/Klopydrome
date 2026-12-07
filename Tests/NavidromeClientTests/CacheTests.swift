import XCTest
@testable import NavidromeClient

final class CacheTests: XCTestCase {

    private var tempDir: URL!
    private var cache: CacheManager!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheTests-\(UUID().uuidString)", isDirectory: true)
        cache = CacheManager(rootURL: tempDir)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testWriteAndRead() async throws {
        let data = Data("hello".utf8)
        try await cache.write(data: data, to: .covers, key: "abc-300.img")
        let hasFile = await cache.hasFile(for: .covers, key: "abc-300.img")
        XCTAssertTrue(hasFile)
        let readData = await cache.readData(for: .covers, key: "abc-300.img")
        XCTAssertEqual(readData, data)
    }

    func testMoveFile() async throws {
        let source = tempDir.appendingPathComponent("tmp.bin")
        try Data("payload".utf8).write(to: source)
        let url = try await cache.moveFile(from: source, to: .streams, key: "song1.mp3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    func testKeySanitization() {
        let bad = cache.fileURL(for: .covers, key: "../evil/name with spaces😀")
        XCTAssertFalse(bad.path.contains(".."))
        XCTAssertFalse(bad.path.contains(" "))
    }

    func testFileKeysListsOnDiskFiles() async throws {
        try await cache.write(data: Data("a".utf8), to: .streams, key: "song1.mp3")
        try await cache.write(data: Data("b".utf8), to: .streams, key: "song2.flac")
        try await cache.write(data: Data("c".utf8), to: .streams, key: "song3.mp3")
        await cache.removeFile(for: .streams, key: "song2.flac")
        // Extensions survive sanitization so AVPlayer can sniff the format of
        // a cached stream by its file name; the list reports on-disk names,
        // which match what `isCached` looks up.
        let streamKeys = await cache.fileKeys(for: .streams)
        let coverKeys = await cache.fileKeys(for: .covers)
        XCTAssertEqual(Set(streamKeys), ["song1.mp3", "song3.mp3"])
        XCTAssertTrue(coverKeys.isEmpty)
    }

    /// A stream's cache file must keep its audio extension (AVPlayer resolves
    /// local file formats from the file name), and the file must be seekable
    /// by the same key afterwards.
    func testStreamFileKeepsExtension() async throws {
        let source = tempDir.appendingPathComponent("tmp.bin")
        try Data("payload".utf8).write(to: source)
        let url = try await cache.moveFile(from: source, to: .streams, key: "song1.mp3")
        XCTAssertEqual(url.pathExtension, "mp3")
        let hasFile = await cache.hasFile(for: .streams, key: "song1.mp3")
        XCTAssertTrue(hasFile)
    }

    func testEvictionByTotalLimit() async throws {
        let small = CacheLimits(maxTotalBytes: 300, maxCoversBytes: 300,
                                maxStreamsBytes: 300, maxMetadataBytes: 300)
        await cache.setLimits(small)
        try await cache.write(data: Data(repeating: 1, count: 200), to: .streams, key: "one.mp3")
        try await cache.write(data: Data(repeating: 2, count: 200), to: .streams, key: "two.mp3")
        // After the second write, eviction should have removed the oldest file.
        let hasOne = await cache.hasFile(for: .streams, key: "one.mp3")
        let hasTwo = await cache.hasFile(for: .streams, key: "two.mp3")
        XCTAssertTrue(hasTwo, "newest file should survive")
        XCTAssertFalse(hasOne, "oldest file should have been evicted")
        let total = await cache.totalBytesAsync()
        XCTAssertLessThanOrEqual(total, 300)
    }

    func testClear() async throws {
        try await cache.write(data: Data([1]), to: CacheKind.metadata, key: "k1")
        try await cache.write(data: Data([2]), to: CacheKind.metadata, key: "k2")
        await cache.clear(kind: CacheKind.metadata)
        let has1 = await cache.hasFile(for: CacheKind.metadata, key: "k1")
        let has2 = await cache.hasFile(for: CacheKind.metadata, key: "k2")
        XCTAssertFalse(has1)
        XCTAssertFalse(has2)
    }

    func testMetadataKeyStable() {
        let a = [URLQueryItem(name: "query", value: "hi"), URLQueryItem(name: "size", value: "20")]
        let b = [URLQueryItem(name: "size", value: "20"), URLQueryItem(name: "query", value: "hi")]
        XCTAssertEqual(CacheManager.metadataKey(endpoint: "search3", params: a),
                       CacheManager.metadataKey(endpoint: "search3", params: b))
    }

    // MARK: Artist discography cache

    func testDiscographyCacheRoundTrip() async throws {
        let pool = [SubsonicSong(id: "s1", title: "t1"),
                    SubsonicSong(id: "s2", title: "t2")]
        let initial = await cache.cachedDiscography(for: "artist-1")
        XCTAssertNil(initial)
        await cache.cacheDiscography(pool, for: "artist-1")
        let cached1 = await cache.cachedDiscography(for: "artist-1")
        XCTAssertEqual(cached1, pool)
        let cached2 = await cache.cachedDiscography(for: "artist-2")
        XCTAssertNil(cached2)
    }

    func testClearEmptiesDiscographyCache() async throws {
        await cache.cacheDiscography([SubsonicSong(id: "s1")], for: "artist-1")
        await cache.clear()
        let cached = await cache.cachedDiscography(for: "artist-1")
        XCTAssertNil(cached)
    }

    func testOverwriteDoesNotInflateBytes() async throws {
        let key = "sample.img"
        try await cache.write(data: Data(repeating: 1, count: 100), to: .covers, key: key)
        var count = await cache.bytesAsync(for: .covers)
        XCTAssertEqual(count, 100)

        try await cache.write(data: Data(repeating: 2, count: 150), to: .covers, key: key)
        count = await cache.bytesAsync(for: .covers)
        XCTAssertEqual(count, 150)

        let source = tempDir.appendingPathComponent("move_source.bin")
        try Data(repeating: 3, count: 180).write(to: source)
        _ = try await cache.moveFile(from: source, to: .covers, key: key)
        count = await cache.bytesAsync(for: .covers)
        XCTAssertEqual(count, 180)
    }

    func testProtectedKeysImmuneFromEviction() async throws {
        let small = CacheLimits(maxTotalBytes: 300, maxCoversBytes: 300,
                                maxStreamsBytes: 300, maxMetadataBytes: 300)
        await cache.setLimits(small)
        await cache.setProtectedKeys(["offline.mp3"])

        try await cache.write(data: Data(repeating: 1, count: 200), to: .streams, key: "offline.mp3")
        try await cache.write(data: Data(repeating: 2, count: 200), to: .streams, key: "stream.mp3")

        let hasOffline = await cache.hasFile(for: .streams, key: "offline.mp3")
        XCTAssertTrue(hasOffline, "Protected offline file must survive eviction even if older")
    }

    func testClearPreservingProtectedStreamsKeepsOfflineFiles() async throws {
        await cache.setProtectedKeys(["offline.flac"])
        try await cache.write(data: Data(repeating: 1, count: 256), to: .streams, key: "offline.flac")
        try await cache.write(data: Data(repeating: 2, count: 128), to: .streams, key: "temp.mp3")

        await cache.clear(kind: .streams, preservingProtected: true)

        let hasOffline = await cache.hasFile(for: .streams, key: "offline.flac")
        let hasTemp = await cache.hasFile(for: .streams, key: "temp.mp3")
        let remainingBytes = await cache.bytesAsync(for: .streams)
        XCTAssertTrue(hasOffline)
        XCTAssertFalse(hasTemp)
        XCTAssertEqual(remainingBytes, 256)
    }

    func testSetLimitsTriggersImmediateEviction() async throws {
        let large = CacheLimits(maxTotalBytes: 10_000, maxCoversBytes: 10_000,
                                maxStreamsBytes: 10_000, maxMetadataBytes: 10_000)
        await cache.setLimits(large)
        try await cache.write(data: Data(repeating: 1, count: 500), to: .streams, key: "old.mp3")
        try await cache.write(data: Data(repeating: 2, count: 500), to: .streams, key: "new.mp3")

        let small = CacheLimits(maxTotalBytes: 600, maxCoversBytes: 600,
                                maxStreamsBytes: 600, maxMetadataBytes: 600)
        await cache.setLimits(small)

        let hasNew = await cache.hasFile(for: .streams, key: "new.mp3")
        let hasOld = await cache.hasFile(for: .streams, key: "old.mp3")
        XCTAssertTrue(hasNew)
        XCTAssertFalse(hasOld, "setLimits must immediately evict over-limit files")
    }

    func testProtectedStreamsExceedingTotalLimitDoNotEvictNewCoversOrMetadata() async throws {
        let small = CacheLimits(maxTotalBytes: 300, maxCoversBytes: 300,
                                maxStreamsBytes: 300, maxMetadataBytes: 300)
        await cache.setLimits(small)
        await cache.setProtectedKeys(["offline1.flac", "offline2.flac"])

        try await cache.write(data: Data(repeating: 1, count: 400), to: .streams, key: "offline1.flac")
        try await cache.write(data: Data(repeating: 2, count: 400), to: .streams, key: "offline2.flac")
        try await cache.write(data: Data(repeating: 3, count: 100), to: .covers, key: "cover-600.img")
        try await cache.write(data: Data(repeating: 4, count: 100), to: .metadata, key: "lyrics_1")

        let hasCover = await cache.hasFile(for: .covers, key: "cover-600.img")
        let hasMetadata = await cache.hasFile(for: .metadata, key: "lyrics_1")
        let hasOffline1 = await cache.hasFile(for: .streams, key: "offline1.flac")
        XCTAssertTrue(hasCover)
        XCTAssertTrue(hasMetadata)
        XCTAssertTrue(hasOffline1)
    }

    func testSanitizeCapsFilenameAt255UTF8BytesAndPreventsTraversal() {
        let longKey = String(repeating: "ж", count: 200) + ".flac"
        let url = cache.fileURL(for: .streams, key: longKey)
        XCTAssertLessThanOrEqual(url.lastPathComponent.utf8.count, 255)
        XCTAssertEqual(url.pathExtension, "flac")

        let traversalRoot = CacheManager.root(forServer: "..")
        XCTAssertNotEqual(traversalRoot.lastPathComponent, "..")
        XCTAssertTrue(traversalRoot.path.contains("NavidromeSwift"))
    }

    func testConcurrentEnsureTotalsDoesNotLivelock() async throws {
        let streamsDir = cache.directory(for: .streams)
        try FileManager.default.createDirectory(at: streamsDir, withIntermediateDirectories: true)
        for index in 0..<8 {
            let fileURL = streamsDir.appendingPathComponent("track-\(index).flac")
            try Data(repeating: UInt8(index), count: 1024).write(to: fileURL)
        }

        let freshCache = CacheManager(rootURL: tempDir)
        let results = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    await freshCache.bytesAsync(for: .streams)
                }
            }
            var totals: [Int] = []
            for await value in group {
                totals.append(value)
            }
            return totals
        }

        XCTAssertEqual(results.count, 16)
        XCTAssertTrue(results.allSatisfy { $0 == 8 * 1024 })
    }

    func testSanitizeLongMultiByteExtCapsAt255AndAddProtectedKeysPreservesProtection() async throws {
        let longMultiByteExtKey = "track." + String(repeating: "ж", count: 20)
        let url = cache.fileURL(for: .streams, key: longMultiByteExtKey)
        XCTAssertLessThanOrEqual(url.lastPathComponent.utf8.count, 255)

        let small = CacheLimits(maxTotalBytes: 300, maxCoversBytes: 300,
                                maxStreamsBytes: 300, maxMetadataBytes: 300)
        await cache.setLimits(small)
        await cache.addProtectedKeys(["p1.flac"])
        await cache.addProtectedKeys(["p1.flac"])
        try await cache.write(data: Data(repeating: 1, count: 400), to: .streams, key: "p1.flac")
        try await cache.write(data: Data(repeating: 2, count: 100), to: .covers, key: "c-keep.img")

        let hasProtected = await cache.hasFile(for: .streams, key: "p1.flac")
        let hasCover = await cache.hasFile(for: .covers, key: "c-keep.img")
        XCTAssertTrue(hasProtected)
        XCTAssertTrue(hasCover)
    }
}