import XCTest
@testable import Klopydrome
import NavidromeClient

final class ServerProfileTests: XCTestCase {
    func testStorageKeyGenerationIsDeterministic() {
        let key1 = ServerProfile.makeStorageKey(url: "https://music.example.com:4533/nav", username: "alice")
        let key2 = ServerProfile.makeStorageKey(url: "https://music.example.com:4533/nav", username: "alice")
        XCTAssertEqual(key1, key2)
        XCTAssertFalse(key1.isEmpty)
        XCTAssertTrue(key1.contains("music.example.com"))
        XCTAssertTrue(key1.contains("alice"))
    }

    func testStorageKeyDiffersByPortOrUsername() {
        let key1 = ServerProfile.makeStorageKey(url: "https://music.example.com:4533", username: "alice")
        let key2 = ServerProfile.makeStorageKey(url: "https://music.example.com:4534", username: "alice")
        let key3 = ServerProfile.makeStorageKey(url: "https://music.example.com:4533", username: "bob")

        XCTAssertNotEqual(key1, key2)
        XCTAssertNotEqual(key1, key3)
    }

    func testKeychainAccountUsesStorageKey() {
        let profile = ServerProfile(
            name: "Home",
            url: "https://music.home.arpa:4533",
            username: "user"
        )
        XCTAssertEqual(profile.keychainAccount, "profile:\(profile.storageKey)")
    }

    func testProfileCodableRoundTrip() throws {
        let original = ServerProfile(
            name: "Office",
            url: "https://office.example.com",
            username: "worker",
            authMode: .passwordMD5,
            allowInsecureHTTP: true,
            lastConnectedAt: Date(timeIntervalSince1970: 1000000)
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ServerProfile.self, from: data)

        XCTAssertEqual(original.id, decoded.id)
        XCTAssertEqual(original.name, decoded.name)
        XCTAssertEqual(original.url, decoded.url)
        XCTAssertEqual(original.username, decoded.username)
        XCTAssertEqual(original.authMode, decoded.authMode)
        XCTAssertEqual(original.allowInsecureHTTP, decoded.allowInsecureHTTP)
        XCTAssertEqual(original.storageKey, decoded.storageKey)
        XCTAssertEqual(original.keychainAccount, decoded.keychainAccount)
    }

    @MainActor
    func testTeardownActiveSessionClearsLibraryPlaylistsAndState() {
        let app = AppState()
        let dummyPlaylist = PlaylistSummary(
            id: "pl-1",
            name: "Favorites",
            songCount: 10,
            duration: 120,
            created: "2026-11-21T00:00:00Z",
            changed: "2026-11-21T00:00:00Z"
        )
        app.library.playlists = [dummyPlaylist]
        app.nav.selectedPlaylist = dummyPlaylist
        app.nav.selected = .playlists
        XCTAssertFalse(app.library.playlists.isEmpty)
        XCTAssertNotNil(app.nav.selectedPlaylist)

        app.teardownActiveSession()

        XCTAssertTrue(app.library.playlists.isEmpty)
        XCTAssertNil(app.nav.selectedPlaylist)
        XCTAssertEqual(app.nav.selected, .home)
    }

    func testServerDraftValidationAndNormalization() {
        var draft = ServerDraft(
            name: "Main",
            urlString: "music.example.com:4533",
            username: "user",
            password: "secret"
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

    @MainActor
    func testPasswordForLoginPrefillDoesNotLeakCachedPasswordAcrossProfiles() {
        let app = AppState()
        let profileA = ServerProfile(
            id: UUID(),
            name: "Server A",
            url: "https://a.example.com",
            username: "alice",
            authMode: .token
        )
        let profileB = ServerProfile(
            id: UUID(),
            name: "Server B",
            url: "https://b.example.com",
            username: "bob",
            authMode: .token
        )
        app.serverProfiles = [profileA, profileB]
        app.activeProfileID = profileB.id
        app.cachedKeychainAccount = profileA.keychainAccount
        app.cachedKeychainPassword = "secret-from-profile-a"
        app.didReadKeychainPassword = true

        XCTAssertNil(app.passwordForLoginPrefill(for: profileB))
        XCTAssertNil(app.passwordForLoginPrefill())
    }
}
