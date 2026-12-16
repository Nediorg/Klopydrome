import Foundation
import os
import XCTest
@testable import NavidromeClient

final class SSOCredentialsTests: XCTestCase {
    override func tearDown() {
        super.tearDown()
        MockSSOURLProtocol.requestHandler = nil
    }

    func testSSOCookieHostDomainPathExpiryAndSecureMatching() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let sessionCookie = SSOCookie(
            name: "CF_Authorization",
            value: "token-123",
            domain: ".example.com",
            path: "/music",
            expiresDate: now.addingTimeInterval(3600),
            isSecure: true,
            isHTTPOnly: true
        )
        let expiredCookie = SSOCookie(
            name: "old",
            value: "gone",
            domain: "music.example.com",
            path: "/",
            expiresDate: now.addingTimeInterval(-10),
            isSecure: false,
            isHTTPOnly: false
        )

        let matchingURL = URL(string: "https://music.example.com/music/rest/ping.view")!
        let siblingDomainURL = URL(string: "https://other.example.com/music/rest/ping.view")!
        let wrongPathURL = URL(string: "https://music.example.com/other")!
        let insecureURL = URL(string: "http://music.example.com/music/rest/ping.view")!

        XCTAssertTrue(sessionCookie.matches(url: matchingURL, serverHost: "music.example.com", now: now))
        XCTAssertFalse(sessionCookie.matches(url: siblingDomainURL, serverHost: "music.example.com", now: now))
        XCTAssertFalse(sessionCookie.matches(url: wrongPathURL, serverHost: "music.example.com", now: now))
        XCTAssertFalse(sessionCookie.matches(url: insecureURL, serverHost: "music.example.com", now: now))
        XCTAssertFalse(expiredCookie.matches(url: matchingURL, serverHost: "music.example.com", now: now))
    }

    func testRelevantCookiesFiltersThirdPartyAndExpiredCookies() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let serverURL = URL(string: "https://music.example.com/app/")!

        let sessionCookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "authelia_session", .value: "sess-abc", .domain: ".example.com", .path: "/"
        ]))
        let persistentCookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "cf_clearance", .value: "clear-xyz", .domain: "music.example.com", .path: "/",
            .expires: now.addingTimeInterval(7200)
        ]))
        let expiredCookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "expired", .value: "0", .domain: "music.example.com", .path: "/",
            .expires: now.addingTimeInterval(-60)
        ]))
        let thirdPartyCookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "idp_pref", .value: "foo", .domain: "accounts.google.com", .path: "/"
        ]))

        let filtered = SSOCookie.relevantCookies(
            from: [sessionCookie, persistentCookie, expiredCookie, thirdPartyCookie],
            for: serverURL,
            now: now
        )
        XCTAssertEqual(Set(filtered.map(\.name)), ["authelia_session", "cf_clearance"])
    }

    func testAuthModeCodableBackwardsCompatibility() throws {
        for mode in AuthMode.allCases {
            let encoded = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(AuthMode.self, from: encoded)
            XCTAssertEqual(decoded, mode)
        }
        XCTAssertEqual(AuthMode(rawValue: "sso"), .sso)
    }

    func testSubsonicClientSSOURLSigningKeepsTokenAndSaltStable() throws {
        let client = makeMockSSOClient(cookies: [])
        let url1 = try client.buildURL(endpoint: "ping", params: [], json: true)
        let query1 = URLComponents(url: url1, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query1.first { $0.name == "u" }?.value, "sso-alice")
        XCTAssertEqual(query1.first { $0.name == "t" }?.value, "fixed-sub-token")
        XCTAssertEqual(query1.first { $0.name == "s" }?.value, "fixed-salt")
        XCTAssertNil(query1.first { $0.name == "p" })

        client.rotateSessionCredentials()
        let url2 = try client.buildURL(endpoint: "ping", params: [], json: true)
        let query2 = URLComponents(url: url2, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query2.first { $0.name == "t" }?.value, "fixed-sub-token")
        XCTAssertEqual(query2.first { $0.name == "s" }?.value, "fixed-salt")
    }

    func testSubsonicClientSSOInjectsHostCookiesAndCapturesRollingSetCookie() async throws {
        let initialCookie = SSOCookie(
            name: "sso_sess",
            value: "initial-1",
            domain: "music.example.com",
            path: "/",
            isSecure: true,
            isHTTPOnly: true
        )
        let client = makeMockSSOClient(cookies: [initialCookie])
        let updatedLock = OSAllocatedUnfairLock<(count: Int, latest: SSOSessionCredentials?)>(
            initialState: (0, nil)
        )
        client.setOnSSOCredentialsUpdated { updated in
            updatedLock.withLock {
                $0.count += 1
                $0.latest = updated
            }
        }

        let capturedCookie = OSAllocatedUnfairLock<String?>(initialState: nil)
        MockSSOURLProtocol.requestHandler = { request in
            capturedCookie.withLock { $0 = request.value(forHTTPHeaderField: "Cookie") }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "application/json",
                    "Set-Cookie": "sso_sess=rotated-2; Path=/; Secure; HttpOnly"
                ]
            )!
            return (response, Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#.utf8))
        }

        try await client.pingProbe(timeout: 5)
        XCTAssertEqual(capturedCookie.withLock { $0 }, "sso_sess=initial-1")
        let state = updatedLock.withLock { $0 }
        XCTAssertEqual(state.count, 1)
        XCTAssertEqual(state.latest?.cookies.first?.value, "rotated-2")
        XCTAssertEqual(
            client.cookieHeader(for: URL(string: "https://music.example.com/rest/stream?id=1")!),
            "sso_sess=rotated-2"
        )
        XCTAssertNil(client.cookieHeader(for: URL(string: "https://cdn.lastfm.org/image.jpg")!))
    }

    func testSubsonicClientSSOClassifies403HTMLAndCrossOriginRedirectAsAuthRequired() async {
        let scenarios: [(HTTPURLResponse, Data)] = [
            (
                HTTPURLResponse(
                    url: URL(string: "https://music.example.com/rest/ping")!,
                    statusCode: 403, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                )!,
                Data(#"{"error":"forbidden"}"#.utf8)
            ),
            (
                HTTPURLResponse(
                    url: URL(string: "https://music.example.com/rest/ping")!,
                    statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=utf-8"]
                )!,
                Data("<!DOCTYPE html><html><body>Login</body></html>".utf8)
            ),
            (
                HTTPURLResponse(
                    url: URL(string: "https://idp.external.example/oauth2/authorize")!,
                    statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
                )!,
                Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#.utf8)
            )
        ]

        for (mockResponse, mockData) in scenarios {
            let client = makeMockSSOClient(cookies: [])
            let events = OSAllocatedUnfairLock<[TransportHealthEvent]>(initialState: [])
            client.onHealthEvent = { event in events.withLock { $0.append(event) } }
            MockSSOURLProtocol.requestHandler = { _ in (mockResponse, mockData) }

            do {
                try await client.pingProbe(timeout: 5)
                XCTFail("Expected authRequired for status \(mockResponse.statusCode)")
            } catch let error as SubsonicError {
                XCTAssertEqual(error, .authRequired)
                XCTAssertEqual(TransportErrorClassifier.classify(error), .authFailure)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(events.withLock { $0 }.contains {
                if case .failure(.authFailure, _) = $0 { return true }
                return false
            })
        }
    }

    func testNavidromeAPISSOPreloadsJWTRotatesAndSkipsPasswordLoginOn401() async throws {
        let baseURL = URL(string: "https://music.example.com")!
        let sso = SSOSessionCredentials(
            username: "sso-alice",
            jwtToken: "initial-jwt",
            subsonicToken: "sub-tok",
            subsonicSalt: "sub-salt",
            cookies: [SSOCookie(name: "proxy_cookie", value: "c1", domain: "music.example.com", isSecure: true)]
        )
        let jar = SSOSessionCookieJar(serverURL: baseURL, credentials: sso)
        let api = NavidromeAPI(
            baseURL: baseURL, username: "sso-alice", password: "",
            ssoCredentials: sso, cookieJar: jar, session: makeIsolatedMockSession()
        )

        let state = OSAllocatedUnfairLock<(loginAttempted: Bool, saw401: Bool)>(initialState: (false, false))
        MockSSOURLProtocol.requestHandler = { request in
            let url = request.url!
            if url.path.contains("auth/login") || url.path.contains("api/authenticate") {
                state.withLock { $0.loginAttempted = true }
            }
            let firstCall = state.withLock { cur -> Bool in
                let isFirst = !cur.saw401
                cur.saw401 = true
                return isFirst
            }
            if firstCall {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "proxy_cookie=c1")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-ND-Authorization"), "Bearer initial-jwt")
                let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json", "x-nd-authorization": "Bearer refreshed-jwt-2"]
                )!
                return (response, Data(#"{"id":"pl-1","name":"SSO Playlist"}"#.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
        }

        let playlist = try await api.getPlaylist(id: "pl-1")
        XCTAssertEqual(playlist.id, "pl-1")
        XCTAssertEqual(jar.snapshot().jwtToken, "refreshed-jwt-2")

        do {
            _ = try await api.getPlaylist(id: "pl-1")
            XCTFail("Expected unauthorized error on 401 in SSO mode")
        } catch let error as NavidromeAPIError {
            guard case .unauthorized = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertFalse(state.withLock { $0.loginAttempted })
    }

    private func makeIsolatedMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSSOURLProtocol.self]
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }

    private func makeMockSSOClient(cookies: [SSOCookie]) -> SubsonicClient {
        let sso = SSOSessionCredentials(
            username: "sso-alice",
            jwtToken: "jwt-1",
            subsonicToken: "fixed-sub-token",
            subsonicSalt: "fixed-salt",
            cookies: cookies
        )
        return SubsonicClient(
            config: SubsonicConfig(
                baseURL: URL(string: "https://music.example.com")!,
                username: "sso-alice",
                password: "",
                authMode: .sso,
                ssoCredentials: sso
            ),
            session: makeIsolatedMockSession()
        )
    }
}

private final class MockSSOURLProtocol: URLProtocol {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
