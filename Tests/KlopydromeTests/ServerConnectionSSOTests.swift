import Foundation
import XCTest
@testable import Klopydrome
import NavidromeClient

final class ServerConnectionSSOTests: XCTestCase {
    func testServerProfileSSOAccountUsesStorageKeyAndPreservesCodable() throws {
        let profile = ServerProfile(
            name: "Work SSO",
            url: "https://music.corp.example/nav",
            username: "sso-user",
            authMode: .sso
        )
        XCTAssertEqual(profile.keychainAccount, "profile:\(profile.storageKey)")
        XCTAssertEqual(profile.ssoKeychainAccount, "sso:\(profile.storageKey)")

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(ServerProfile.self, from: data)
        XCTAssertEqual(decoded.authMode, .sso)
        XCTAssertEqual(decoded.ssoKeychainAccount, profile.ssoKeychainAccount)
    }

    func testServerDraftEnablesSSOOnValidAddressWithoutPassword() {
        let draft = ServerDraft(
            name: "",
            urlString: "music.example.com:4533",
            username: "",
            password: ""
        )
        XCTAssertEqual(draft.normalizedURL?.absoluteString, "https://music.example.com:4533")
        XCTAssertFalse(draft.isValid)
    }

    @MainActor
    func testSSOTargetOriginMatchingRespectsHostPortAndSubpath() {
        let rootTarget = URL(string: "https://music.example.com")!
        XCTAssertTrue(
            SSOWebAuthSheet.Coordinator.matchesTargetOrigin(
                URL(string: "https://music.example.com/app/#/album")!,
                target: rootTarget
            )
        )
        XCTAssertFalse(
            SSOWebAuthSheet.Coordinator.matchesTargetOrigin(
                URL(string: "https://auth.example.com/login")!,
                target: rootTarget
            )
        )
        XCTAssertFalse(
            SSOWebAuthSheet.Coordinator.matchesTargetOrigin(
                URL(string: "https://music.example.com:8443/app/")!,
                target: rootTarget
            )
        )

        let subpathTarget = URL(string: "https://example.com/music")!
        XCTAssertTrue(
            SSOWebAuthSheet.Coordinator.matchesTargetOrigin(
                URL(string: "https://example.com/music/app/")!,
                target: subpathTarget
            )
        )
        XCTAssertFalse(
            SSOWebAuthSheet.Coordinator.matchesTargetOrigin(
                URL(string: "https://example.com/other/app/")!,
                target: subpathTarget
            )
        )
    }

    @MainActor
    func testMakeSubsonicConfigForSSOPreservesTokensAndEmptyPassword() throws {
        let app = AppState()
        let credentials = SSOSessionCredentials(
            username: "sso-user",
            jwtToken: "jwt-token",
            subsonicToken: "sub-token",
            subsonicSalt: "sub-salt",
            cookies: [
                SSOCookie(name: "cf", value: "abc", domain: "music.example.com", path: "/", isSecure: true)
            ]
        )

        let config = try app.makeSubsonicConfig(
            url: "https://music.example.com",
            credentials: .sso(credentials),
            allowInsecureHTTP: false
        )

        XCTAssertEqual(config.authMode, .sso)
        XCTAssertEqual(config.username, "sso-user")
        XCTAssertEqual(config.password, "")
        XCTAssertEqual(config.ssoCredentials, credentials)
    }
}
