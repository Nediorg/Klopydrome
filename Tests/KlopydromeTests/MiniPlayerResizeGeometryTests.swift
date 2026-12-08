import XCTest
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
    func testNonLiveWindowWillResizePreservesUserCompactSideAndBoundsApplyCleanly() {
        let controller = MiniPlayerPanelController()
        controller.userCompactSide = 360
        let panel = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 480, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )

        let returned = controller.windowWillResize(panel, to: NSSize(width: 480, height: 480))
        XCTAssertEqual(returned.width, 480, accuracy: 0.001)
        XCTAssertEqual(returned.height, 480, accuracy: 0.001)
        XCTAssertEqual(controller.userCompactSide, 360, accuracy: 0.001)

        controller.applyResizeBounds(for: panel, detailOpen: true)
        XCTAssertEqual(panel.resizeIncrements, NSSize(width: 1, height: 1))
        XCTAssertEqual(panel.contentMaxSize.width, MiniPlayerLayout.maximumCompactSide, accuracy: 0.001)

        controller.applyResizeBounds(for: panel, detailOpen: false)
        XCTAssertEqual(panel.contentAspectRatio, NSSize(width: 1, height: 1))
        XCTAssertEqual(panel.contentMaxSize.height, MiniPlayerLayout.maximumCompactSide, accuracy: 0.001)
    }

    func testBlurCacheIsStrictlyScopedToCoverArtKey() {
        let cache = MiniPlayerVariableBlurCache.shared
        defer { cache.clear() }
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
        defer { cache.clear() }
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
}
