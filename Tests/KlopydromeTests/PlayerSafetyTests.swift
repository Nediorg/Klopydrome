import XCTest
import NavidromeClient
@testable import Klopydrome

@MainActor
final class PlayerSafetyTests: XCTestCase {
    func testDestroyedMPVEngineRefusesLateLoad() async {
        let engine = MPVPlaybackEngine()
        engine.destroyAsync()
        let url = URL(fileURLWithPath: "/tmp/nonexistent.mp3")
        do {
            try await engine.load(url: url)
            XCTFail("Expected destroyed engine to reject late load")
        } catch is CancellationError {
            XCTAssertFalse(engine.isLoaded)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPauseRestoresRetryBudgetWhenCancellingPendingRecovery() {
        let player = Player()
        player.setEngineKindForTesting(.mpv)
        player.queue = [SubsonicSong(id: "s1", title: "Track", duration: 240)]
        player.currentIndex = 0
        player.currentSourceURL = URL(string: "https://example.com/rest/stream?id=s1")
        player.isPlaying = true

        XCTAssertTrue(player.recoverRemoteStreamIfPossible(at: 45))
        XCTAssertEqual(player.remoteStreamRetryCount, 1)

        player.pause()
        XCTAssertEqual(player.remoteStreamRetryCount, 0)
        player.stop()
    }

    func testTurnShuffleOffPreservesInsertedCurrentSong() {
        let s1 = SubsonicSong(id: "s1", title: "One")
        let s2 = SubsonicSong(id: "s2", title: "Two")
        let inserted = SubsonicSong(id: "inserted", title: "Inserted")

        let player = Player()
        player.queue = [s1, s2]
        player.currentIndex = 0
        player.setShuffleEnabled(true)

        player.queue.insert(inserted, at: 1)
        player.currentIndex = 1
        XCTAssertEqual(player.currentSong?.id, "inserted")

        player.setShuffleEnabled(false)
        XCTAssertEqual(player.currentSong?.id, "inserted")
        XCTAssertEqual(player.currentIndex, 0)
        XCTAssertEqual(player.queue.map(\.id), ["inserted", "s1", "s2"])
        player.stop()
    }

    func testPausedCrossfadeVolumeUsesPausedClock() {
        let player = Player()
        player.setEngineKindForTesting(.mpv)
        let now = CFAbsoluteTimeGetCurrent()
        player.activeCrossfade = ActiveCrossfade(
            successorID: "s2",
            startTime: now - 10,
            duration: 6,
            pausedAt: now - 9.5
        )
        player.isCrossfading = true
        player.volume = 1.0
        player.applyMPVVolumes()

        XCTAssertGreaterThan(player.mpvEngine.volume, 0.8)
        player.cancelCrossfade()
    }
}
