import XCTest
import NavidromeClient
@testable import Klopydrome

@MainActor
final class SessionIsolationTests: XCTestCase {
    func testStaleClientHealthEventDoesNotDegradeNewSession() async throws {
        let app = AppState()
        app.serverConfig.url = "https://server-b.example"
        let configA = SubsonicConfig(
            baseURL: URL(string: "https://server-a.example")!,
            username: "alice",
            password: "pw"
        )
        let clientA = SubsonicClient(config: configA)
        app.attachHealthHooks(to: clientA, navidrome: nil)
        app.updateConnectionState(.online)

        app.advanceSessionEpoch()
        clientA.onHealthEvent?(.failure(.serverUnreachable, message: "offline"))
        clientA.onHealthEvent?(.failure(.serverUnreachable, message: "offline"))
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(app.connectionState.isOnline)
    }

    func testInvalidatePlaylistDetailPreservesActivePlaybackContext() {
        let app = AppState()
        let summary = PlaylistSummary(
            id: "pl-active",
            name: "Roadtrip",
            songCount: 2,
            duration: 300
        )
        app.player.playbackContext = .playlist(summary)
        app.invalidatePlaylistDetail(for: "pl-active")
        XCTAssertEqual(app.player.currentPlaylist?.id, "pl-active")
    }

    func testLyricsStoreStorageScopeIsolatesTimingPreferences() {
        let scopeA = "test-scope-a-\(UUID().uuidString)"
        let scopeB = "test-scope-b-\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removeObject(forKey: "lyricTimeOffsets.\(scopeA)")
            UserDefaults.standard.removeObject(forKey: "lyricTimeRates.\(scopeA)")
            UserDefaults.standard.removeObject(forKey: "lyricTimeOffsets.\(scopeB)")
            UserDefaults.standard.removeObject(forKey: "lyricTimeRates.\(scopeB)")
        }

        let store = LyricsStore()
        store.configureStorageScope(scopeA)
        store.loadedForSongID = "song-1"
        store.timeOffsetSeconds = 1.25
        store.timeRate = 1.05

        store.configureStorageScope(scopeB)
        store.loadedForSongID = "song-1"
        XCTAssertEqual(store.timeOffsetSeconds, 0)
        XCTAssertEqual(store.timeRate, 1.0)

        store.configureStorageScope(scopeA)
        store.loadedForSongID = "song-1"
        XCTAssertEqual(store.timeOffsetSeconds, 1.25, accuracy: 0.001)
        XCTAssertEqual(store.timeRate, 1.05, accuracy: 0.001)
    }

    func testUpdateHomeSnapshotRetainsErrorAndDoesNotMarkLoadedOnTotalFailure() {
        let app = AppState()
        app.updateHomeSnapshot(
            shelves: [.newest: [], .frequent: []],
            shelfErrors: [.newest: "timeout", .frequent: "timeout"],
            favoritesArtists: nil,
            favoritesAlbums: nil
        )
        XCTAssertFalse(app.library.homeShelvesLoaded)
        XCTAssertEqual(app.library.homeShelfErrors[.newest], "timeout")
        XCTAssertEqual(app.library.homeShelfErrors[.frequent], "timeout")
    }

    func testMovePlaylistTrackThrowsWhenOffline() async {
        let app = AppState()
        app.navidrome = nil
        do {
            try await app.movePlaylistTrack(playlistId: "pl-1", fromIndex: 0, toIndex: 1)
            XCTFail("Expected offline error")
        } catch let error as SubsonicError {
            XCTAssertEqual(error, .offline)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
