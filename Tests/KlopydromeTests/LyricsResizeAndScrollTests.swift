import SwiftUI
import XCTest
import NavidromeClient
@testable import Klopydrome

@MainActor
final class LyricsResizeAndScrollTests: XCTestCase {
    func testLyricsScrollAnimatorNotifiesOnVerticalClipResizeAndReflectsJump() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 300))
        let docView = FlippedLyricsDocumentView(frame: NSRect(x: 0, y: 0, width: 360, height: 1400))
        let anchorView = NSView(frame: .zero)
        docView.addSubview(anchorView)
        scrollView.documentView = docView
        scrollView.layoutSubtreeIfNeeded()

        let coordinator = LyricsScrollAnimator.Coordinator()
        coordinator.hostedView = anchorView
        var resizeCount = 0
        coordinator.onViewportSizeChange = { resizeCount += 1 }
        coordinator.setupScrollObserversIfNeeded()

        coordinator.jump(to: 420)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, 420, accuracy: 0.5)

        scrollView.setFrameSize(NSSize(width: 360, height: 300))
        scrollView.layoutSubtreeIfNeeded()
        XCTAssertEqual(resizeCount, 0)

        scrollView.setFrameSize(NSSize(width: 360, height: 480))
        scrollView.layoutSubtreeIfNeeded()
        XCTAssertEqual(resizeCount, 1)

        coordinator.teardown()
    }

    func testLyricsViewKeepsActiveLineCenteredAcrossVerticalResize() {
        let (app, panel, hosting) = Self.makeHostedLyricsPanel(
            initialTime: 50.5,
            size: NSSize(width: 320, height: 400)
        )
        defer { panel.contentView = nil }

        var scrollView: NSScrollView?
        XCTAssertTrue(Self.pumpPanelUntil(panel: panel) {
            scrollView = Self.findScrollView(in: hosting)
            return (scrollView?.contentView.bounds.origin.y ?? 0) > 50
        })
        guard let scrollView else { return XCTFail("Expected NSScrollView inside LyricsView") }

        let initialOriginY = scrollView.contentView.bounds.origin.y
        for height in Array(stride(from: 380, through: 220, by: -40)) + Array(stride(from: 260, through: 460, by: 40)) {
            Self.resizeHostedPanel(panel, hosting: hosting, size: NSSize(width: 320, height: CGFloat(height))) {
                abs(scrollView.contentView.bounds.height - CGFloat(height)) <= 1.0
                    && abs(scrollView.contentView.bounds.origin.y - initialOriginY) <= 2.0
            }
        }
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, initialOriginY, accuracy: 2.0)

        app.player.currentTime = 115.5
        let settleDeadline = Date().addingTimeInterval(0.6)
        while Date() < settleDeadline {
            panel.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let endOriginY = Self.settledScrollOriginY(panel: panel, scrollView: scrollView, above: initialOriginY + 50)
        XCTAssertGreaterThan(endOriginY, initialOriginY + 50)

        for height in [CGFloat(220), CGFloat(480)] {
            XCTAssertTrue(Self.resizeHostedPanel(panel, hosting: hosting, size: NSSize(width: 320, height: height)) {
                abs(scrollView.contentView.bounds.height - height) <= 1.0
                    && abs(scrollView.contentView.bounds.origin.y - endOriginY) <= 2.0
            })
            XCTAssertEqual(scrollView.contentView.bounds.origin.y, endOriginY, accuracy: 2.0)
        }
    }

    private static func makeHostedLyricsPanel(
        initialTime: Double,
        size: NSSize
    ) -> (AppState, NSPanel, NSHostingView<AnyView>) {
        let app = AppState()
        let song = SubsonicSong(
            id: "lyrics-resize-song",
            title: "Track",
            album: "Album",
            artist: "Artist",
            duration: 180
        )
        app.player.queue = [song]
        app.player.currentIndex = 0
        app.player.currentTime = initialTime
        app.lyrics.loadedForSongID = song.id
        app.lyrics.syncedLines = (0..<24).map { index in
            SyncedLine(start: Double(index) * 5_000, value: "Lyric line number \(index)")
        }

        let hosting = NSHostingView(
            rootView: AnyView(
                LyricsView()
                    .environment(app)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            )
        )
        hosting.sizingOptions = []
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        panel.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        return (app, panel, hosting)
    }

    private static func settledScrollOriginY(panel: NSPanel, scrollView: NSScrollView, above minY: CGFloat) -> CGFloat {
        var settled: CGFloat = 0
        var lastSampleY: CGFloat = -1
        _ = pumpPanelUntil(panel: panel, timeout: 1.5) {
            let currentY = scrollView.contentView.bounds.origin.y
            let isSettled = currentY > minY && abs(currentY - lastSampleY) < 0.1
            lastSampleY = currentY
            if isSettled { settled = currentY }
            return isSettled
        }
        return settled
    }

    @discardableResult
    private static func resizeHostedPanel(
        _ panel: NSPanel,
        hosting: NSView,
        size: NSSize,
        condition: () -> Bool
    ) -> Bool {
        panel.setContentSize(size)
        hosting.frame = NSRect(origin: .zero, size: size)
        return pumpPanelUntil(panel: panel, timeout: 1.0, condition)
    }

    private static func pumpPanelUntil(panel: NSPanel, timeout: TimeInterval = 1.0, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            panel.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            if condition() { return true }
        }
        return condition()
    }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView { return sv }
        for sub in view.subviews {
            if let found = findScrollView(in: sub) { return found }
        }
        return nil
    }
}

private final class FlippedLyricsDocumentView: NSView {
    override var isFlipped: Bool { true }
}
