import XCTest
import NavidromeClient
@testable import Klopydrome

@MainActor
final class NavigationAndStateMachineTests: XCTestCase {
    private func makeSong(_ id: String) -> SubsonicSong {
        SubsonicSong(id: id, title: "Song \(id)", artist: "Artist")
    }

    func testSelectSectionClearsSelectedPlaylistAndBothHistories() {
        let app = AppState()
        let playlist = PlaylistSummary(id: "pl-1", name: "Mix")
        app.selectPlaylist(playlist)
        app.pushDestination(.album(SubsonicAlbum(id: "alb-1", title: "Album")))
        app.navigateBack()

        XCTAssertEqual(app.nav.selectedPlaylist?.id, "pl-1")
        XCTAssertFalse(app.nav.forwardHistory.isEmpty)

        let versionBefore = app.nav.navVersion
        app.selectSection(.home)

        XCTAssertEqual(app.nav.selected, .home)
        XCTAssertNil(app.nav.selectedPlaylist)
        XCTAssertTrue(app.nav.history.isEmpty)
        XCTAssertTrue(app.nav.forwardHistory.isEmpty)
        XCTAssertEqual(app.nav.navVersion, versionBefore + 1)
    }

    func testPlaylistLoadStateCannotBeCompleteAndFailedSimultaneously() {
        let summary = PlaylistSummary(id: "pl-1", name: "Test", songCount: 1, changed: "2026-01-01")
        var state = PlaylistLoadState(summary: summary)
        state.songs = [makeSong("s1")]
        state.phase = .complete

        XCTAssertTrue(state.isComplete)
        XCTAssertNil(state.error)
        XCTAssertTrue(state.matches(summary))

        state.phase = .failed("timeout")
        XCTAssertFalse(state.isComplete)
        XCTAssertEqual(state.error, "timeout")
        XCTAssertFalse(state.matches(summary))
    }

    func testServerConfigEffectiveLyricsCountdownRespectsStoredPreference() {
        var config = ServerConfig.empty
        XCTAssertTrue(config.effectiveLyricsCountdownEnabled)
        config.lyricsCountdownEnabled = false
        XCTAssertFalse(config.effectiveLyricsCountdownEnabled)
        config.lyricsCountdownEnabled = true
        XCTAssertTrue(config.effectiveLyricsCountdownEnabled)
    }

    func testSmartQueryDecodingNDJSONThrowsOnMalformedPayload() {
        XCTAssertThrowsError(try SmartQuery(decodingNDJSON: .object([:])))
        XCTAssertThrowsError(try SmartQuery(decodingNDJSON: .string("invalid")))
    }

    func testPlayerInsertAndRemoveBatchMaintainQueueAndSingleStart() {
        let player = Player()
        var startedSongIDs: [String] = []
        player.onTrackRequest = { song in
            startedSongIDs.append(song.id)
        }

        let s1 = makeSong("1")
        let s2 = makeSong("2")
        let s3 = makeSong("3")
        let s4 = makeSong("4")

        player.setQueue([s2, s3], startAt: 0, autoPlay: false, recordHistory: false)
        startedSongIDs.removeAll()

        player.insert([s1], at: 0)
        XCTAssertEqual(player.queue.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(player.currentIndex, 1)
        XCTAssertTrue(startedSongIDs.isEmpty)

        player.insert([s4], at: 3)
        player.removeBatch(at: IndexSet([0, 1]))
        XCTAssertEqual(player.queue.map(\.id), ["3", "4"])
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(startedSongIDs, ["3"])
    }

    func testOpenCreatePlaylistReplacesPreviousRequestAtomically() {
        let app = AppState()
        let playlist = PlaylistSummary(id: "pl-1", name: "Existing")
        var firstCallbackCount = 0

        app.openCreatePlaylist(existing: playlist) {
            firstCallbackCount += 1
        }
        XCTAssertEqual(app.playlistModalRequest?.existing?.id, "pl-1")

        app.openCreatePlaylist(songs: [makeSong("1")])
        XCTAssertNil(app.playlistModalRequest?.existing)
        XCTAssertEqual(app.playlistModalRequest?.songs.map(\.id), ["1"])
        app.playlistModalRequest?.onSaved?()
        XCTAssertEqual(firstCallbackCount, 0)
    }
}
