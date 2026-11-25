import XCTest
@testable import Klopydrome

final class LoginServerAddressTests: XCTestCase {
    func testServerDraftValidationAndNormalization() {
        var draft = ServerDraft(
            name: "Main",
            urlString: "music.example.com:4533",
            username: "user",
            password: "secret",
            allowSelfSignedCert: true
        )

        XCTAssertTrue(draft.isValid)
        XCTAssertEqual(draft.normalizedURL?.absoluteString, "https://music.example.com:4533")

        draft.password = ""
        XCTAssertFalse(draft.isValid)

        draft.password = "secret"
        draft.username = "   "
        XCTAssertFalse(draft.isValid)

        draft.username = "user"
        draft.urlString = "ftp://files.example.com"
        XCTAssertNil(draft.normalizedURL)
        XCTAssertFalse(draft.isValid)

        draft.urlString = "http://192.168.1.50:4533"
        XCTAssertTrue(draft.isValid)
        XCTAssertEqual(draft.normalizedURL?.absoluteString, "http://192.168.1.50:4533")
    }
}
