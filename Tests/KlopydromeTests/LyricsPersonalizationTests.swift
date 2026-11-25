import XCTest
import NavidromeClient
@testable import Klopydrome

// MARK: - Word Clusters

final class LyricsWordClusterTests: XCTestCase {
    func testWordWhiteFadeSettlesFromWhiteToSungColor() {
        XCTAssertEqual(KaraokeLine.wordSettledOpacity(at: 9.9, wordStart: 10, sungAt: 11), 0.5)
        XCTAssertEqual(KaraokeLine.wordSettledOpacity(at: 10, wordStart: 10, sungAt: 11), 1)
        let middle = KaraokeLine.wordSettledOpacity(at: 10.14, wordStart: 10, sungAt: 11)
        XCTAssertLessThan(middle, 1)
        XCTAssertGreaterThan(middle, 0.85)
        XCTAssertEqual(KaraokeLine.wordSettledOpacity(at: 10.3, wordStart: 10, sungAt: 11), 0.85)
    }

    @MainActor
    func testLyricsRenderClockFreezesOnBuffering() async throws {
        let clock = LyricsRenderClock()
        clock.synchronize(time: 10.0, isPlaying: true, rate: 1.0)
        try await Task.sleep(nanoseconds: 50_000_000)
        let timeWhilePlaying = clock.currentTime
        XCTAssertGreaterThan(timeWhilePlaying, 10.0)
        XCTAssertTrue(clock.shouldAnimate)

        clock.synchronize(time: 10.0, isPlaying: false, rate: 1.0)
        let frozenTime = clock.currentTime
        XCTAssertFalse(clock.shouldAnimate)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(clock.currentTime, frozenTime, "Clock must freeze when buffering")
    }

    func testLineWrapWidthGuaranteesScaledFit() {
        let wrap = LyricsView.lineWrapWidth(viewportWidth: 900, horizontalPadding: 40)
        XCTAssertEqual(wrap * KaraokeLine.maxLineScale, 820, accuracy: 0.001)
        XCTAssertEqual(
            LyricsView.lineWrapWidth(viewportWidth: 10, horizontalPadding: 40),
            0,
            accuracy: 0.001
        )
    }
}
