import SwiftUI
import XCTest
import NavidromeClient
@testable import Klopydrome

/// `MiniPlayerResizeGeometry.contentSize` applies to the OPEN detail panel
/// only. The collapsed square is enforced natively by the panel's 1:1
/// `contentAspectRatio` and is intentionally not re-derived here.
final class MiniPlayerResizeGeometryTests: XCTestCase {

    func testVerticalResizeStretchesPanelAndKeepsArtworkWidth() {
        let size = MiniPlayerResizeGeometry.contentSize(
            requested: NSSize(width: 420, height: 900),
            current: NSSize(width: 420, height: 720)
        )

        XCTAssertEqual(size.width, 420, accuracy: 0.001)
        XCTAssertEqual(size.height, 900, accuracy: 0.001)
        XCTAssertEqual(size.height - size.width, 480, accuracy: 0.001)
    }

    func testHorizontalResizeKeepsWindowHeightAndPanelGivesUpSpace() {
        let size = MiniPlayerResizeGeometry.contentSize(
            requested: NSSize(width: 560, height: 800),
            current: NSSize(width: 420, height: 800)
        )

        XCTAssertEqual(size.width, 560, accuracy: 0.001)
        XCTAssertEqual(size.height, 800, accuracy: 0.001)
        XCTAssertEqual(size.height - size.width, 240, accuracy: 0.001)
    }

    func testHorizontalShrinkReturnsSpaceToThePanel() {
        let size = MiniPlayerResizeGeometry.contentSize(
            requested: NSSize(width: 380, height: 800),
            current: NSSize(width: 420, height: 800)
        )

        XCTAssertEqual(size.width, 380, accuracy: 0.001)
        XCTAssertEqual(size.height, 800, accuracy: 0.001)
    }

    func testHorizontalGrowStopsAtPanelMinimum() {
        let size = MiniPlayerResizeGeometry.contentSize(
            requested: NSSize(width: 600, height: 720),
            current: NSSize(width: 420, height: 720)
        )

        XCTAssertEqual(size.width, 600, accuracy: 0.001)
        XCTAssertEqual(
            size.height - size.width,
            MiniPlayerLayout.minimumDetailHeight,
            accuracy: 0.001
        )
    }

    func testDetailPanelKeepsMinimumHeightDuringVerticalResize() {
        let size = MiniPlayerResizeGeometry.contentSize(
            requested: NSSize(width: 420, height: 430),
            current: NSSize(width: 420, height: 720)
        )

        XCTAssertEqual(size.width, 420, accuracy: 0.001)
        XCTAssertEqual(
            size.height - size.width,
            MiniPlayerLayout.minimumDetailHeight,
            accuracy: 0.001
        )
    }

    func testDiagonalResizeRoutesExtraHeightIntoPanel() {
        let size = MiniPlayerResizeGeometry.contentSize(
            requested: NSSize(width: 500, height: 830),
            current: NSSize(width: 420, height: 720)
        )

        XCTAssertEqual(size.width, 500, accuracy: 0.001)
        XCTAssertEqual(size.height, 830, accuracy: 0.001)
    }

    func testDetailContentWidthClampedToMaximum() {
        let size = MiniPlayerResizeGeometry.contentSize(
            requested: NSSize(width: 750, height: 900),
            current: NSSize(width: 420, height: 720)
        )

        XCTAssertEqual(size.width, MiniPlayerLayout.maximumCompactSide, accuracy: 0.001)
    }

    private static func makeBitmapImage(width: Int, height: Int, color: NSColor) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            color.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    @MainActor
    func testPanelControllerTracksUserCompactSideOnResize() {
        let controller = MiniPlayerPanelController()
        let panel = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 480, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        let size = controller.windowWillResize(panel, to: NSSize(width: 480, height: 480))
        XCTAssertEqual(size.width, 480, accuracy: 0.001)
        XCTAssertEqual(size.height, 480, accuracy: 0.001)
    }

    func testBlurCacheIsStrictlyScopedToCoverArtKey() {
        let cache = MiniPlayerVariableBlurCache.shared
        let size = CGSize(width: 320, height: 320)

        let unknownKey = "non-existent-art-\(UUID().uuidString)"
        XCTAssertNil(cache.cached(coverArt: unknownKey, targetSize: size))

        let keyA = "art-a-\(UUID().uuidString)"
        let dummyImage = Self.makeBitmapImage(width: 320, height: 320, color: .red)

        let renderedA = cache.renderBlur(coverArt: keyA, source: dummyImage, targetSize: size)
        XCTAssertNotNil(renderedA)
        XCTAssertNotNil(cache.cached(coverArt: keyA, targetSize: size))

        let keyB = "art-b-\(UUID().uuidString)"
        XCTAssertNil(cache.cached(coverArt: keyB, targetSize: size))
    }

    func testRenderBlurAspectFillsNonSquareSource() {
        let cache = MiniPlayerVariableBlurCache.shared
        let targetSize = CGSize(width: 320, height: 320)
        let key = "landscape-art-\(UUID().uuidString)"

        let landscapeImage = Self.makeBitmapImage(width: 800, height: 450, color: .blue)

        let rendered = cache.renderBlur(coverArt: key, source: landscapeImage, targetSize: targetSize)
        let unwrapped = try? XCTUnwrap(rendered)
        XCTAssertNotNil(unwrapped)
        if let size = unwrapped?.size {
            XCTAssertEqual(size.width, 320, accuracy: 0.001)
            XCTAssertEqual(size.height, 320, accuracy: 0.001)
        }
    }

    @MainActor
    func testWindowDidResizeUpdatesUserCompactSideWithoutInLiveResize() {
        let controller = MiniPlayerPanelController()
        let panel = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: NSSize(width: 480, height: 480)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        panel.delegate = controller
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: panel))
        XCTAssertEqual(controller.userCompactSide, 480, accuracy: 0.001)
    }

    @MainActor
    func testNonLiveWindowDidResizeDoesNotClobberUserDetailHeight() {
        let controller = MiniPlayerPanelController()
        controller.userDetailHeight = 360
        let panel = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: NSSize(width: 420, height: 420)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        panel.delegate = controller
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: panel))
        XCTAssertEqual(controller.userDetailHeight, 360, accuracy: 0.001)
    }

    @MainActor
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

    @MainActor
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

    @MainActor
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

    @MainActor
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

    @MainActor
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

    @MainActor
    private static func pumpPanelUntil(panel: NSPanel, timeout: TimeInterval = 1.0, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            panel.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            if condition() { return true }
        }
        return condition()
    }

    @MainActor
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
