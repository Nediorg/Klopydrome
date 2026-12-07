import XCTest
@testable import Klopydrome
import NavidromeClient

extension OfflineMutationAndConfirmationTests {
    func testOfflinePlaylistCreateWithPublicFlagPersists() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("test_mutations.json")
        let store = OfflineMutationStore(fileURL: fileURL)

        await store.recordPlaylistCreate(
            name: "Public Playlist",
            songIDs: ["s1", "s2"],
            comment: "My comment",
            isPublic: true
        )

        let mutations = await store.currentMutations()
        XCTAssertEqual(mutations.playlists.count, 1)
        XCTAssertEqual(mutations.playlists.first?.playlistName, "Public Playlist")
        XCTAssertEqual(mutations.playlists.first?.isPublic, true)
        XCTAssertEqual(mutations.playlists.first?.comment, "My comment")

        let reloaded = OfflineMutationStore(fileURL: fileURL)
        let reloadedMutations = await reloaded.currentMutations()
        XCTAssertEqual(reloadedMutations.playlists.first?.isPublic, true)
    }

    func testOfflineMutationStorePlaylistRemoveSongs() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("test_mutations.json")
        let store = OfflineMutationStore(fileURL: fileURL)

        await store.recordPlaylistRemove(playlistID: "pl-rem-idx", indices: [1, 3])

        let mutations = await store.currentMutations()
        XCTAssertEqual(mutations.playlists.count, 1)
        XCTAssertEqual(mutations.playlists.first?.type, .removeSongs)
        XCTAssertEqual(mutations.playlists.first?.playlistID, "pl-rem-idx")
        XCTAssertEqual(mutations.playlists.first?.indices, [1, 3])

        let reloaded = OfflineMutationStore(fileURL: fileURL)
        let reloadedMutations = await reloaded.currentMutations()
        XCTAssertEqual(reloadedMutations.playlists.first?.indices, [1, 3])
    }

    func testFlushQueuedPlaylistsBlocksSubsequentMutationOnSamePlaylistAfterTransientFailure() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = OfflineMutationStore(fileURL: tempDir.appendingPathComponent("mutations.json"))
        await store.recordPlaylistAdd(playlistID: "pl-1", songIDs: ["s1"])
        await store.recordPlaylistRemove(playlistID: "pl-1", indices: [0])
        await store.recordPlaylistAdd(playlistID: "pl-2", songIDs: ["s2"])

        PlaylistFlushStubProtocol.reset()
        defer { PlaylistFlushStubProtocol.reset() }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [PlaylistFlushStubProtocol.self]
        let config = SubsonicConfig(
            baseURL: URL(string: "https://stub.invalid")!,
            username: "tester",
            password: "secret",
            authMode: .token
        )
        let client = SubsonicClient(config: config, session: URLSession(configuration: sessionConfig))

        let app = AppState()
        app.serverConfig = .empty
        app.serverConfig.effectiveSuppressOfflinePrompts = true
        app.client = client
        app.offlineMutationStore = store

        await app.flushOfflineMutations(promptUser: false)

        let requests = PlaylistFlushStubProtocol.recordedURLs()
        XCTAssertFalse(
            requests.contains { $0.contains("songIndexToRemove") },
            "Subsequent remove mutation on pl-1 must not run after earlier transient failure"
        )
        XCTAssertTrue(requests.contains { $0.contains("playlistId=pl-2") })

        let remaining = await store.currentMutations().playlists
        XCTAssertEqual(remaining.map(\.playlistID), ["pl-1", "pl-1"])
        XCTAssertEqual(remaining.map(\.type), [.addSongs, .removeSongs])
    }
}

private final class PlaylistFlushStubProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var urls: [String] = []

    static func reset() {
        lock.lock()
        urls.removeAll()
        lock.unlock()
    }

    static func recordedURLs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let urlString = request.url?.absoluteString ?? ""
        Self.lock.lock()
        Self.urls.append(urlString)
        Self.lock.unlock()

        if urlString.contains("playlistId=pl-1") {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }

        let body: Data
        if urlString.contains("getPlaylists") {
            body = Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1","playlists":{"playlist":[]}}}"#.utf8)
        } else {
            body = Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#.utf8)
        }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://stub.invalid")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
