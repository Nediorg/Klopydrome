import XCTest
@testable import NavidromeClient

final class ClientReliabilityTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        ReliabilityMockProtocol.handler = nil
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReliabilityMockProtocol.self]
        return URLSession(configuration: config)
    }

    func testDuplicateOpenSubsonicExtensionsMergeVersionsWithoutCrashing() {
        let config = SubsonicConfig(
            baseURL: URL(string: "https://reliability.test")!,
            username: "u",
            password: "p"
        )
        let client = SubsonicClient(config: config, session: makeSession())
        client.setOpenSubsonicExtensions([
            OpenSubsonicExtension(name: "formPost", versions: [1]),
            OpenSubsonicExtension(name: "formPost", versions: [2]),
            OpenSubsonicExtension(name: "songLyrics", versions: [1])
        ])
        XCTAssertTrue(client.supportsExtension("formPost", version: 1))
        XCTAssertTrue(client.supportsExtension("formPost", version: 2))
        XCTAssertTrue(client.supportsExtension("songLyrics", version: 1))
    }

    func testBuildURLPreservesBaseURLQueryItems() throws {
        let config = SubsonicConfig(
            baseURL: URL(string: "https://reliability.test/music?proxyToken=abc123")!,
            username: "u",
            password: "p"
        )
        let client = SubsonicClient(config: config, session: makeSession())
        let url = try client.buildURL(endpoint: "ping", params: [URLQueryItem(name: "extra", value: "1")])
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(items.contains(URLQueryItem(name: "proxyToken", value: "abc123")))
        XCTAssertTrue(items.contains(URLQueryItem(name: "extra", value: "1")))
    }

    func testPostEnvelopeDoesNotRetryOn502() async {
        let config = SubsonicConfig(
            baseURL: URL(string: "https://reliability.test")!,
            username: "u",
            password: "p"
        )
        let client = SubsonicClient(config: config, session: makeSession())
        client.setSupportedExtensions(["formPost"])

        let attempts = LockedBox(0)
        ReliabilityMockProtocol.handler = { request in
            attempts.withValue { $0 += 1 }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 502,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }

        do {
            _ = try await client.createPlaylist(name: "New List", songIds: ["s1"])
            XCTFail("Expected 502 failure")
        } catch SubsonicError.http(let status) {
            XCTAssertEqual(status, 502)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(attempts.value, 1)
    }

    func testGetPlaylistChunkedReportsEnvelopeAuthFailureToHealth() async {
        let config = SubsonicConfig(
            baseURL: URL(string: "https://reliability.test")!,
            username: "u",
            password: "p"
        )
        let client = SubsonicClient(config: config, session: makeSession())
        let events = LockedBox<[TransportHealthEvent]>([])
        client.onHealthEvent = { event in
            events.withValue { $0.append(event) }
        }

        ReliabilityMockProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let body = #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":40,"message":"Wrong username or password"}}}"#
            return (response, Data(body.utf8))
        }

        do {
            for try await _ in client.getPlaylistChunked(id: "pl-1") {}
            XCTFail("Expected server auth error")
        } catch SubsonicError.server(let code, _) {
            XCTAssertEqual(code, 40)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let recorded = events.value
        XCTAssertFalse(recorded.contains(.success))
        XCTAssertTrue(recorded.contains { event in
            if case .failure(.authFailure, _) = event { return true }
            return false
        })
    }

    func testDecodingErrorDoesNotEmbedRawBody() {
        let secretBody = Data("<html>secret-session-cookie=xyz</html>".utf8)
        let err = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "invalid json"))
        let description = SubsonicDecodingContext.describe(err, from: secretBody)
        XCTAssertFalse(description.contains("secret-session-cookie"))
        XCTAssertFalse(description.contains("<html>"))
    }

    func testNavidromeAPIConcurrentLoginIsSingleFlightAndEscapesSlashInID() async throws {
        let api = NavidromeAPI(
            baseURL: URL(string: "https://reliability.test")!,
            username: "admin",
            password: "secret",
            session: makeSession()
        )
        let loginCount = LockedBox(0)
        let capturedPath = LockedBox<String?>(nil)

        ReliabilityMockProtocol.handler = { request in
            let url = request.url!
            if url.path.hasSuffix("/auth/login") {
                Thread.sleep(forTimeInterval: 0.05)
                loginCount.withValue { $0 += 1 }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"token":"tok-1"}"#.utf8))
            }
            capturedPath.withValue { $0 = url.absoluteString }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"id":"a/b","name":"Slash"}"#.utf8))
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { try await api.login() }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(loginCount.value, 1)

        let playlist = try await api.getPlaylist(id: "a/b")
        XCTAssertEqual(playlist.id, "a/b")
        XCTAssertTrue(capturedPath.value?.contains("/api/playlist/a%2Fb") == true)
    }

    func testCacheManagerSanitizePreventsCollisionsAndHysteresisEvictsBelowLimit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReliabilityCache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CacheManager(rootURL: root)

        let urlSlash = cache.fileURL(for: .covers, key: "a/b-300.img")
        let urlUnderscore = cache.fileURL(for: .covers, key: "a_b-300.img")
        XCTAssertNotEqual(urlSlash.lastPathComponent, urlUnderscore.lastPathComponent)
        XCTAssertEqual(cache.fileURL(for: .streams, key: "song1.mp3").lastPathComponent, "song1.mp3")

        await cache.setLimits(CacheLimits(
            maxTotalBytes: 1000,
            maxCoversBytes: 1000,
            maxStreamsBytes: 1000,
            maxMetadataBytes: 1000
        ))
        for idx in 1...6 {
            try await cache.write(data: Data(repeating: UInt8(idx), count: 200), to: .covers, key: "c\(idx).img")
        }
        let coverBytes = await cache.bytesAsync(for: .covers)
        XCTAssertLessThanOrEqual(coverBytes, 850)

        let first = await cache.firstExistingData(for: .covers, keys: ["missing.img", "c6.img"])
        XCTAssertEqual(first?.key, "c6.img")
        XCTAssertEqual(first?.data.count, 200)
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ value: T) {
        self.storage = value
    }

    var value: T {
        lock.withLock { storage }
    }

    func withValue(_ body: (inout T) -> Void) {
        lock.withLock { body(&storage) }
    }
}

private final class ReliabilityMockProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "reliability.test"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else {
                throw URLError(.badURL)
            }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
