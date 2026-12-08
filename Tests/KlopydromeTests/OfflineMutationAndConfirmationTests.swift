import XCTest
@testable import Klopydrome
import NavidromeClient

@MainActor
final class OfflineMutationAndConfirmationTests: XCTestCase {
    func testOfflineMutationStorePersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("test_mutations.json")
        let store = OfflineMutationStore(fileURL: fileURL)

        await store.recordStar(id: "song-1", kind: .song, isStarred: true)
        await store.recordStar(id: "album-1", kind: .album, isStarred: false)
        await store.recordRating(songID: "song-2", rating: 5)

        let initial = await store.currentMutations()
        let songKey = OfflineMutations.starKey(id: "song-1", kind: .song)
        let albumKey = OfflineMutations.starKey(id: "album-1", kind: .album)
        XCTAssertEqual(initial.stars.count, 2)
        XCTAssertEqual(initial.stars[songKey]?.isStarred, true)
        XCTAssertEqual(initial.stars[songKey]?.kind, .song)
        XCTAssertEqual(initial.stars[albumKey]?.isStarred, false)
        XCTAssertEqual(initial.ratings["song-2"]?.rating, 5)

        // Reload fresh store from the same disk file
        let reloadedStore = OfflineMutationStore(fileURL: fileURL)
        let reloaded = await reloadedStore.currentMutations()
        XCTAssertEqual(reloaded.stars.count, 2)
        XCTAssertEqual(reloaded.ratings.count, 1)
        XCTAssertEqual(reloaded.ratings["song-2"]?.rating, 5)

        // Remove star and verify update persists
        await reloadedStore.removeStars(ids: ["song-1"])
        let afterRemove = await reloadedStore.currentMutations()
        XCTAssertNil(afterRemove.stars[songKey])
        XCTAssertNotNil(afterRemove.stars[albumKey])

        // Clear all mutations
        await reloadedStore.clear()
        let cleared = await reloadedStore.currentMutations()
        XCTAssertTrue(cleared.stars.isEmpty)
        XCTAssertTrue(cleared.ratings.isEmpty)
    }

    func testConfirmOfflineActionWhenOnlineOrSuppressed() {
        let app = AppState()
        app.isOfflineSession = false
        app.serverConfig.effectiveSuppressOfflineActionWarning = false

        // When online, confirmOfflineAction always returns true without prompt
        XCTAssertTrue(app.confirmOfflineAction())

        // When offline but suppressed in preferences, returns true without prompt
        app.isOfflineSession = true
        app.serverConfig.effectiveSuppressOfflineActionWarning = true
        XCTAssertTrue(app.confirmOfflineAction())
    }

    func testOfflineStarAndRatingQueuedAndRestored() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let app = AppState()
        app.isOfflineSession = true
        app.serverConfig.effectiveSuppressOfflineActionWarning = true
        app.serverConfig.effectiveSuppressOfflinePrompts = false
        app.serverConfig.url = "http://localhost:4533"
        let store = OfflineMutationStore(fileURL: tempDir.appendingPathComponent("mutations.json"))
        app.offlineMutationStore = store

        let song = SubsonicSong(id: "test-track-1", title: "Test Track")
        XCTAssertFalse(app.isStarred(song))
        XCTAssertEqual(app.effectiveRating(for: song), 0)

        app.toggleStar(song)
        XCTAssertTrue(app.isStarred(song))

        app.setRating(4, for: song)
        XCTAssertEqual(app.effectiveRating(for: song), 4)

        let starKey = OfflineMutations.starKey(id: "test-track-1", kind: .song)
        for _ in 0..<40 {
            let current = await store.currentMutations()
            if current.stars[starKey] != nil && current.ratings["test-track-1"] != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let mutations = await store.currentMutations()
        XCTAssertEqual(mutations.stars[starKey]?.isStarred, true)
        XCTAssertEqual(mutations.ratings["test-track-1"]?.rating, 4)

        app.starOverrides.removeAll()
        app.ratingOverrides.removeAll()
        XCTAssertFalse(app.isStarred(song))
        XCTAssertEqual(app.effectiveRating(for: song), 0)

        await app.restorePendingOfflineMutations()
        XCTAssertTrue(app.isStarred(song))
        XCTAssertEqual(app.effectiveRating(for: song), 4)
    }

    func testSidebarStatusCardStateResolution() {
        let app = AppState()
        XCTAssertNil(SidebarStatusCard.resolveStatus(for: app))

        app.updateConnectionState(.degraded(reason: .serverUnreachable(nil), nextRetryAt: nil, consecutiveFailures: 1))
        XCTAssertEqual(
            SidebarStatusCard.resolveStatus(for: app),
            .offline(reason: .serverUnreachable(nil), canReconnect: true)
        )

        app.updateConnectionState(.degraded(reason: .noNetwork, nextRetryAt: nil, consecutiveFailures: 1))
        XCTAssertEqual(
            SidebarStatusCard.resolveStatus(for: app),
            .offline(reason: .noNetwork, canReconnect: true)
        )

        app.updateConnectionState(.degraded(reason: .authRequired("Invalid"), nextRetryAt: nil, consecutiveFailures: 1))
        XCTAssertEqual(
            SidebarStatusCard.resolveStatus(for: app),
            .offline(reason: .authRequired("Invalid"), canReconnect: false)
        )

        app.serverConfig.forceOfflineMode = true
        app.updateConnectionState(.manualOffline)
        XCTAssertEqual(
            SidebarStatusCard.resolveStatus(for: app),
            .offline(reason: .manual, canReconnect: false)
        )
        app.serverConfig.forceOfflineMode = false

        app.updateConnectionState(.reconnecting(previousReason: .serverUnreachable(nil)))
        XCTAssertEqual(
            SidebarStatusCard.resolveStatus(for: app),
            .connecting
        )

        app.updateConnectionState(.connecting(attempt: 1))
        XCTAssertEqual(
            SidebarStatusCard.resolveStatus(for: app),
            .connecting
        )
        app.updateConnectionState(.online)

        app.isServerScanning = true
        XCTAssertEqual(
            SidebarStatusCard.resolveStatus(for: app),
            .scanningLibrary
        )

        app.isFlushingOfflineMutations = true
        XCTAssertEqual(
            SidebarStatusCard.resolveStatus(for: app),
            .applyingChanges
        )
    }

    func testOfflineMutationStorePlaylistActionsPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("test_playlist_mutations.json")
        let store = OfflineMutationStore(fileURL: fileURL)

        await store.recordPlaylistAdd(playlistID: "pl-1", songIDs: ["s-1", "s-2"])
        await store.recordPlaylistCreate(name: "Road Trip", songIDs: ["s-3"], comment: "Summer")

        let current = await store.currentMutations()
        XCTAssertFalse(current.isEmpty)
        XCTAssertEqual(current.playlists.count, 2)
        XCTAssertEqual(current.playlists[0].type, .addSongs)
        XCTAssertEqual(current.playlists[0].playlistID, "pl-1")
        XCTAssertEqual(current.playlists[1].type, .create)
        XCTAssertEqual(current.playlists[1].playlistName, "Road Trip")

        // Reload fresh from disk
        let reloaded = OfflineMutationStore(fileURL: fileURL)
        let reloadedMutations = await reloaded.currentMutations()
        XCTAssertEqual(reloadedMutations.playlists.count, 2)

        // Remove first action
        let firstID = current.playlists[0].id
        await reloaded.removePlaylists(ids: [firstID])
        let afterRemove = await reloaded.currentMutations()
        XCTAssertEqual(afterRemove.playlists.count, 1)
        XCTAssertEqual(afterRemove.playlists[0].playlistName, "Road Trip")
    }

    func testPendingActionsSummaryCategories() {
        let app = AppState()
        var mutations = OfflineMutations()
        XCTAssertTrue(app.pendingActionsSummary(for: mutations).isEmpty)

        mutations.playlists.append(
            QueuedPlaylistAction(
                id: "1",
                type: .addSongs,
                playlistID: "pl-1",
                playlistName: nil,
                songIDs: ["s-1"],
                comment: nil,
                timestamp: Date()
            )
        )
        let playlistSummary = app.pendingActionsSummary(for: mutations)
        XCTAssertEqual(playlistSummary.count, 1)
        XCTAssertFalse(playlistSummary[0].isEmpty)

        mutations.stars["song-1"] = QueuedStarAction(id: "song-1", kind: .song, isStarred: true, timestamp: Date())
        let starAndPlaylist = app.pendingActionsSummary(for: mutations)
        XCTAssertEqual(starAndPlaylist.count, 2)
        XCTAssertEqual(Set(starAndPlaylist).count, 2)
        XCTAssertTrue(starAndPlaylist.contains(playlistSummary[0]))

        mutations.ratings["song-2"] = QueuedRatingAction(songID: "song-2", rating: 5, timestamp: Date())
        let allSummary = app.pendingActionsSummary(for: mutations)
        XCTAssertEqual(allSummary.count, 3)
        XCTAssertEqual(Set(allSummary).count, 3)
        XCTAssertTrue(Set(starAndPlaylist).isSubset(of: Set(allSummary)))
        XCTAssertTrue(allSummary.allSatisfy { !$0.isEmpty })
    }

    func testSetWorkOfflineDisablingWithSuppressedPrompts() async {
        let savedConfigData = UserDefaults.standard.data(forKey: "serverConfig")
        defer {
            if let savedConfigData {
                UserDefaults.standard.set(savedConfigData, forKey: "serverConfig")
            } else {
                UserDefaults.standard.removeObject(forKey: "serverConfig")
            }
        }

        let app = AppState()
        app.serverConfig.forceOfflineMode = true
        app.serverConfig.effectiveSuppressOfflinePrompts = true

        await app.setWorkOffline(false)
        XCTAssertFalse(app.serverConfig.effectiveForceOfflineMode)
    }

    func testServerConfigSeparateOfflineActionAndSyncSuppression() {
        var config = ServerConfig.empty
        XCTAssertFalse(config.effectiveSuppressOfflinePrompts)
        XCTAssertFalse(config.effectiveSuppressOfflineActionWarning)

        config.effectiveSuppressOfflineActionWarning = true
        XCTAssertTrue(config.effectiveSuppressOfflineActionWarning)
        XCTAssertFalse(config.effectiveSuppressOfflinePrompts)

        config.effectiveSuppressOfflinePrompts = true
        XCTAssertTrue(config.effectiveSuppressOfflinePrompts)
        XCTAssertTrue(config.effectiveSuppressOfflineActionWarning)
    }

    func testOfflinePlaylistFollowQueuedAndRestored() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let app = AppState()
        app.isOfflineSession = true
        app.serverConfig.effectiveSuppressOfflineActionWarning = true
        app.serverConfig.effectiveSuppressOfflinePrompts = false
        app.serverConfig.url = "http://localhost:4533"
        let followedDefaultsKey = "followedPlaylists.\(app.effectiveStorageKey)"
        let savedFollowed = UserDefaults.standard.array(forKey: followedDefaultsKey)
        defer {
            if let savedFollowed {
                UserDefaults.standard.set(savedFollowed, forKey: followedDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: followedDefaultsKey)
            }
        }

        let store = OfflineMutationStore(fileURL: tempDir.appendingPathComponent("mutations.json"))
        app.offlineMutationStore = store

        let testPlaylistID = "pl-test-\(UUID().uuidString)"
        app.followedPlaylistIDs.remove(testPlaylistID)
        let playlist = PlaylistSummary(id: testPlaylistID, name: "Favorites Playlist")
        XCTAssertFalse(app.isFollowed(playlist))

        app.toggleFollow(playlist)
        XCTAssertTrue(app.isFollowed(playlist))

        let playlistKey = OfflineMutations.starKey(id: testPlaylistID, kind: .playlist)
        for _ in 0..<40 {
            let current = await store.currentMutations()
            if current.stars[playlistKey] != nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let mutations = await store.currentMutations()
        XCTAssertEqual(mutations.stars[playlistKey]?.isStarred, true)
        XCTAssertEqual(mutations.stars[playlistKey]?.kind, .playlist)

        app.followedPlaylistIDs.removeAll()
        XCTAssertFalse(app.isFollowed(playlist))

        await app.restorePendingOfflineMutations()
        XCTAssertTrue(app.isFollowed(playlist))
    }

    func testOnlineStarFailureFallsBackToQueue() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let app = AppState()
        app.serverConfig.url = "https://music.example.com"
        let client = Self.makeFailingStubClient()
        app.client = client
        let store = OfflineMutationStore(fileURL: tempDir.appendingPathComponent("mutations.json"))
        app.offlineMutationStore = store

        app.pushStarToServer(client: client, id: "fail-star-1", kind: .song, willStar: true)

        let starKey = OfflineMutations.starKey(id: "fail-star-1", kind: .song)
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(15))
            let mutations = await store.currentMutations()
            if mutations.stars[starKey] != nil { break }
        }

        let mutations = await store.currentMutations()
        XCTAssertEqual(mutations.stars[starKey]?.isStarred, true)
        XCTAssertEqual(mutations.stars[starKey]?.kind, .song)
    }

    func testOnlineRatingFailureFallsBackToQueue() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let app = AppState()
        app.serverConfig.url = "https://music.example.com"
        let client = Self.makeFailingStubClient()
        app.client = client
        let store = OfflineMutationStore(fileURL: tempDir.appendingPathComponent("mutations.json"))
        app.offlineMutationStore = store

        app.pushRatingToServer(client: client, id: "fail-rating-1", rating: 5)

        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(15))
            let mutations = await store.currentMutations()
            if mutations.ratings["fail-rating-1"] != nil { break }
        }

        let mutations = await store.currentMutations()
        XCTAssertEqual(mutations.ratings["fail-rating-1"]?.rating, 5)
    }

    private static func makeFailingStubClient() -> SubsonicClient {
        let config = SubsonicConfig(
            baseURL: URL(string: "https://music.example.com")!,
            username: "a",
            password: "b"
        )
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [FailingMutationStubProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        return SubsonicClient(config: config, session: session)
    }
}

private final class FailingMutationStubProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }

    override func stopLoading() {}
}
