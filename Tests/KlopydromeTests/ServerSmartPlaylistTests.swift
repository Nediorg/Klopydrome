import Foundation
import XCTest
@testable import Klopydrome
import NavidromeClient

final class ServerSmartPlaylistTests: XCTestCase {
    override func tearDown() {
        SmartPlaylistURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testEditorTargetPreservesServerPlaylistMetadata() {
        let summary = PlaylistSummary(
            id: "smart-1",
            name: "Smart Mix",
            comment: "Recent favourites",
            isPublic: true,
            validUntil: "2026-08-22T00:00:00Z"
        )

        let target = ServerSmartPlaylist(summary: summary)

        XCTAssertEqual(target.id, "smart-1")
        XCTAssertEqual(target.name, "Smart Mix")
        XCTAssertEqual(target.comment, "Recent favourites")
        XCTAssertEqual(target.isPublic, true)
        XCTAssertNil(target.query)
    }

    @MainActor
    func testServerEditorStartsInRulesLoadingState() {
        let editor = SmartPlaylistEditorView(
            server: ServerSmartPlaylist(id: "smart-1", name: "Smart Mix")
        )

        XCTAssertEqual(editor.initialLoadState, .loading)
    }

    @MainActor
    func testDiscardPromptRequiresSemanticChange() throws {
        let json = #"{"all":[{"gt":{"duration":180}}],"sort":"title"}"#
        let query = try JSONDecoder().decode(SmartQuery.self, from: Data(json.utf8))
        var changedQuery = query
        changedQuery.sort = "artist"

        XCTAssertFalse(SmartPlaylistEditorView.shouldConfirmDiscard(
            name: "Smart Mix", query: query, originalName: "Smart Mix", originalQuery: query
        ))
        XCTAssertTrue(SmartPlaylistEditorView.shouldConfirmDiscard(
            name: "Renamed", query: query, originalName: "Smart Mix", originalQuery: query
        ))
        XCTAssertTrue(SmartPlaylistEditorView.shouldConfirmDiscard(
            name: "Smart Mix", query: changedQuery, originalName: "Smart Mix", originalQuery: query
        ))
    }

    @MainActor
    func testQueryEditorModelForwardsChildRuleAndGroupMutations() throws {
        let json = #"{"all":[{"gt":{"duration":180}}],"sort":"title"}"#
        let query = try JSONDecoder().decode(SmartQuery.self, from: Data(json.utf8))
        let model = QueryEditorModel(root: QueryNode(query: query))
        var notifications = 0
        let cancellable = model.objectWillChange.sink { notifications += 1 }
        defer { cancellable.cancel() }

        XCTAssertEqual(model.ruleCount(), 1)
        model.root.children[0].kind = .rule(QueryRule(field: .duration, op: .gt, value: .init(number: 240)))
        XCTAssertEqual(notifications, 1)

        model.root.children.append(QueryNode(.rule(.empty)))
        XCTAssertEqual(model.ruleCount(), 2)
        XCTAssertGreaterThanOrEqual(notifications, 2)

        model.root.children[1].kind = .rule(QueryRule(field: .loved, op: .is, value: .init(bool: true)))
        XCTAssertGreaterThanOrEqual(notifications, 3)
        XCTAssertEqual(model.root.mapExpr().children[1].value, .bool(true))
    }

    @MainActor
    func testMoveRuleIntoNestedGroup() {
        let root = QueryNode(.group(.all))
        let target = QueryNode(.group(.any))
        let source = QueryNode(.rule(.empty))
        root.children = [target, source]

        XCTAssertTrue(QueryTree.move(nodeID: source.id, intoGroup: target.id, at: 0, root: root))
        XCTAssertEqual(root.children.map(\.id), [target.id])
        XCTAssertEqual(target.children.map(\.id), [source.id])
    }

    @MainActor
    func testLoadServerRulesFetchesAndDecodesSavedRules() async throws {
        let baseURL = try XCTUnwrap(URL(string: "https://navidrome.test"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SmartPlaylistURLProtocol.self]
        let api = NavidromeAPI(baseURL: baseURL, username: "user", password: "password", session: URLSession(configuration: configuration))
        let app = AppState()
        app.navidrome = api

        SmartPlaylistURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/auth/login":
                return Self.response(for: request, body: #"{"token":"test-token"}"#)
            case "/api/playlist/smart-1":
                return Self.response(
                    for: request,
                    body: #"""
                    {
                      "id": "smart-1",
                      "name": "Daily Mix",
                      "rules": {
                        "all": [{"gt": {"duration": 180}}],
                        "sort": "-rating,title",
                        "limit": 42
                      }
                    }
                    """#
                )
            default:
                throw SmartPlaylistURLProtocol.Error.unexpectedRequest(url.path)
            }
        }

        let query = await app.loadServerRules(id: "smart-1")

        XCTAssertEqual(query?.root.children.first?.op, .gt)
        XCTAssertEqual(query?.sort, "-rating,title")
        XCTAssertEqual(query?.limit, 42)
    }

    @MainActor
    func testPreviewSmartQueryCreatesEphemeralPlaylistFetchesSongsAndDeletesIt() async throws {
        let baseURL = try XCTUnwrap(URL(string: "https://navidrome.test"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SmartPlaylistURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let deleteExpectation = expectation(description: "ephemeral preview playlist deleted")
        var createdPathSeen = false

        SmartPlaylistURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/auth/login") { return Self.response(for: request, body: #"{"token":"jwt-preview"}"#) }
            if request.httpMethod == "POST", url.path.hasSuffix("/api/playlist") {
                createdPathSeen = true
                return Self.response(for: request, body: #"{"id":"tmp-preview-1","name":"__preview","public":false}"#)
            }
            if url.path.contains("/rest/getPlaylist") {
                let json = #"{"subsonic-response":{"status":"ok","version":"1.16.1","playlist":{"id":"tmp-preview-1","name":"__preview","entry":[{"id":"s1","title":"Matched Song"}]}}}"#
                return Self.response(for: request, body: json)
            }
            if url.path.contains("/rest/deletePlaylist") {
                deleteExpectation.fulfill()
                return Self.response(for: request, body: #"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#)
            }
            throw URLError(.badURL)
        }
        defer { SmartPlaylistURLProtocol.requestHandler = nil }

        let app = AppState()
        app.navidrome = NavidromeAPI(baseURL: baseURL, username: "user", password: "pw", session: session)
        app.client = SubsonicClient(config: SubsonicConfig(baseURL: baseURL, username: "user", password: "pw"), session: session)
        app.connectionState = .online

        let query = SmartQuery(root: QueryExpr(rule: .is, field: "genre", value: .string("rock")))
        let songs = try await app.previewSmartQuery(query)

        await fulfillment(of: [deleteExpectation], timeout: 2.0)
        XCTAssertTrue(createdPathSeen)
        XCTAssertEqual(songs.map(\.id), ["s1"])
    }

    @MainActor
    func testMigrateLegacyLocalSmartPlaylistsSendsToServerAndCleansUserDefaults() async throws {
        let baseURL = try XCTUnwrap(URL(string: "https://navidrome.test"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SmartPlaylistURLProtocol.self]
        let api = NavidromeAPI(baseURL: baseURL, username: "user", password: "password", session: URLSession(configuration: configuration))
        let app = AppState()
        app.navidrome = api

        let legacyQuery = SmartQuery(
            root: QueryExpr(
                group: .any,
                children: [
                    QueryExpr(rule: .contains, field: "artist", value: .string("Artist One")),
                    QueryExpr(rule: .contains, field: "artist", value: .string("Artist Two"))
                ]
            )
        )
        let legacyPlaylist = SmartPlaylist(name: "Migrated Smart Playlist", query: legacyQuery)
        let encoded = try JSONEncoder().encode([legacyPlaylist])
        UserDefaults.standard.set(encoded, forKey: "smartPlaylists")
        defer { UserDefaults.standard.removeObject(forKey: "smartPlaylists") }

        var didCreatePlaylist = false
        SmartPlaylistURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/auth/login":
                return Self.response(for: request, body: #"{"token":"test-token"}"#)
            case "/api/playlist":
                didCreatePlaylist = true
                return Self.response(
                    for: request,
                    body: #"""
                    {
                      "id": "migrated-1",
                      "name": "Migrated Smart Playlist",
                      "rules": {
                        "any": [{"contains": {"artist": "Artist One"}}, {"contains": {"artist": "Artist Two"}}]
                      }
                    }
                    """#
                )
            default:
                throw SmartPlaylistURLProtocol.Error.unexpectedRequest(url.path)
            }
        }

        await app.migrateLegacyLocalSmartPlaylists()

        XCTAssertTrue(didCreatePlaylist)
        XCTAssertNil(UserDefaults.standard.data(forKey: "smartPlaylists"))
    }

    @MainActor
    func testSmartPlaylistsGuardedAgainstModifications() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let app = AppState()
        let store = OfflineMutationStore(fileURL: tempDir.appendingPathComponent("mutations.json"))
        app.offlineMutationStore = store

        let smart = PlaylistSummary(
            id: "smart-p1",
            name: "Smart Mix",
            validUntil: "2026-11-12T00:00:00Z"
        )
        let normal = PlaylistSummary(
            id: "normal-p1",
            name: "Normal Mix"
        )
        let song = SubsonicSong(id: "song-1", title: "Test", duration: 100)
        var smartState = PlaylistLoadState(summary: smart)
        smartState.songs = [song]
        smartState.phase = .complete
        app.playlistLoadStates["smart-p1"] = smartState
        app.library.playlists = [smart, normal]

        let task = app.queueOfflineAddToPlaylist(playlistID: "smart-p1", songIDs: ["song-1"])
        XCTAssertNil(task)

        await app.addToPlaylist([song], playlistID: "smart-p1", skipOfflineConfirm: true)
        await app.removeSongsFromPlaylist(playlistID: "smart-p1", at: [0], skipOfflineConfirm: true)

        XCTAssertEqual(app.playlistLoadStates["smart-p1"]?.songs.map(\.id), ["song-1"])
        let mutations = await store.currentMutations()
        XCTAssertTrue(mutations.playlists.isEmpty)
        XCTAssertFalse(app.recentPlaylistIDs.contains("smart-p1"))
    }

    private static func response(for request: URLRequest, body: String) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(body.utf8))
    }
}

private final class SmartPlaylistURLProtocol: URLProtocol {
    enum Error: Swift.Error {
        case unexpectedRequest(String)
        case missingHandler
    }

    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "navidrome.test"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        do {
            guard let handler = Self.requestHandler else { throw Error.missingHandler }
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
