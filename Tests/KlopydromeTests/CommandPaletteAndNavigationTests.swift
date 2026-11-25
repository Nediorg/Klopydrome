import XCTest
@testable import Klopydrome
import NavidromeClient

final class CommandPaletteAndNavigationTests: XCTestCase {

    @MainActor
    func testNavigationHistoryForwardAndBackward() {
        let app = AppState()
        let album1 = SubsonicAlbum(id: "alb-1", title: "Album 1")
        let album2 = SubsonicAlbum(id: "alb-2", title: "Album 2")

        XCTAssertFalse(app.canNavigateBack)
        XCTAssertFalse(app.canNavigateForward)

        app.openAlbumInLibrary(album1)
        XCTAssertTrue(app.canNavigateBack)
        XCTAssertFalse(app.canNavigateForward)
        XCTAssertEqual(app.nav.history.count, 1)

        app.openAlbumInLibrary(album2)
        XCTAssertEqual(app.nav.history.count, 2)
        XCTAssertFalse(app.canNavigateForward)

        app.navigateBack()
        XCTAssertEqual(app.nav.history.count, 1)
        XCTAssertTrue(app.canNavigateForward)
        XCTAssertEqual(app.nav.forwardHistory.count, 1)

        app.navigateForward()
        XCTAssertEqual(app.nav.history.count, 2)
        XCTAssertFalse(app.canNavigateForward)

        // New navigation should clear forward history
        app.navigateBack()
        XCTAssertTrue(app.canNavigateForward)
        let album3 = SubsonicAlbum(id: "alb-3", title: "Album 3")
        app.openAlbumInLibrary(album3)
        XCTAssertFalse(app.canNavigateForward)
        XCTAssertTrue(app.nav.forwardHistory.isEmpty)
    }
}
