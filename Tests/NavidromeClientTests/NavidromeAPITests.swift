import XCTest
@testable import NavidromeClient

final class NavidromeAPITests: XCTestCase {

    override func tearDown() {
        super.tearDown()
        MockAPIURLProtocol.requestHandler = nil
    }

    func test401TokenResetAndRelogin() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPIURLProtocol.self]
        let session = URLSession(configuration: config)

        let api = NavidromeAPI(
            baseURL: URL(string: "http://mock.navidrome.test")!,
            username: "admin",
            password: "password",
            session: session
        )

        var loginCount = 0
        var playlistRequestCount = 0

        MockAPIURLProtocol.requestHandler = { [weak self] request in
            guard let self, let url = request.url else { throw MockAPIURLProtocol.MockError.badURL }
            if url.path.hasSuffix("/auth/login") {
                return self.handleLoginRequest(url: url, count: &loginCount)
            } else if url.path.contains("/api/playlist/pl-1") {
                let header = request.value(forHTTPHeaderField: "X-ND-Authorization")
                return self.handlePlaylistRequest(url: url, header: header, count: &playlistRequestCount)
            }
            throw MockAPIURLProtocol.MockError.unhandled(url.path)
        }

        let playlist = try await api.getPlaylist(id: "pl-1")
        XCTAssertEqual(playlist.id, "pl-1")
        XCTAssertEqual(playlist.name, "Smart Playlist")
        XCTAssertEqual(loginCount, 2)
        XCTAssertEqual(playlistRequestCount, 2)
        XCTAssertEqual(api.token, "rotated-jwt-token")
    }

    func testRawJWTRotationHeaderAndNullNDJSONDecoding() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPIURLProtocol.self]
        let session = URLSession(configuration: config)
        let api = NavidromeAPI(
            baseURL: URL(string: "http://mock.navidrome.test")!,
            username: "admin",
            password: "password",
            session: session
        )
        var loginCount = 0
        MockAPIURLProtocol.requestHandler = { [weak self] request in
            guard let self, let url = request.url else { throw MockAPIURLProtocol.MockError.badURL }
            if url.path.hasSuffix("/auth/login") {
                return self.handleLoginRequest(url: url, count: &loginCount)
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "application/json",
                    "x-nd-authorization": "eyJraw-rotated-jwt"
                ]
            )!
            let body = #"{"id":"pl-2","name":"Null Rules","rules":{"all":[{"is":{"loved":true}}],"sort":null}}"#
            return (response, Data(body.utf8))
        }

        let playlist = try await api.getPlaylist(id: "pl-2")
        XCTAssertEqual(playlist.id, "pl-2")
        XCTAssertEqual(api.token, "eyJraw-rotated-jwt")
        if case .object(let rules) = playlist.rules {
            XCTAssertEqual(rules["sort"], .null)
        } else {
            XCTFail("Expected decoded rules object")
        }
    }

    func testMovePlaylistTrackUsesOneBasedNavidromeIndices() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPIURLProtocol.self]
        let session = URLSession(configuration: config)

        let api = NavidromeAPI(
            baseURL: URL(string: "http://mock.navidrome.test")!,
            username: "admin",
            password: "password",
            session: session
        )

        var loginCount = 0
        var capturedPath: String?
        var capturedInsertBefore: String?

        MockAPIURLProtocol.requestHandler = { [weak self] request in
            guard let self, let url = request.url else { throw MockAPIURLProtocol.MockError.badURL }
            if url.path.hasSuffix("/auth/login") {
                return self.handleLoginRequest(url: url, count: &loginCount)
            }
            if request.httpMethod == "PUT", url.path.contains("/api/playlist/pl-1/tracks/") {
                capturedPath = url.path
                if let bodyData = Self.readBody(from: request),
                   let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                    capturedInsertBefore = json["insert_before"] as? String
                }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data("{}".utf8))
            }
            throw MockAPIURLProtocol.MockError.unhandled(url.path)
        }

        try await api.movePlaylistTrack(playlistId: "pl-1", fromIndex: 0, toIndex: 2)

        XCTAssertEqual(capturedPath, "/api/playlist/pl-1/tracks/1")
        XCTAssertEqual(capturedInsertBefore, "3")
    }

    func testUploadPlaylistCoverPreservesMultipartContentTypeAcross401Retry() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAPIURLProtocol.self]
        let session = URLSession(configuration: config)

        let api = NavidromeAPI(
            baseURL: URL(string: "http://mock.navidrome.test")!,
            username: "admin",
            password: "password",
            session: session
        )

        var loginCount = 0
        var uploadContentTypes: [String] = []
        var uploadPaths: [String] = []
        let pngPayload = Data([0x89, 0x50, 0x4E, 0x47])

        MockAPIURLProtocol.requestHandler = { [weak self] request in
            guard let self, let url = request.url else { throw MockAPIURLProtocol.MockError.badURL }
            if url.path.hasSuffix("/auth/login") {
                return self.handleLoginRequest(url: url, count: &loginCount)
            }
            if request.httpMethod == "POST", url.path == "/api/playlist/pl-cover/image" {
                uploadPaths.append(url.path)
                uploadContentTypes.append(request.value(forHTTPHeaderField: "Content-Type") ?? "")
                let body = Self.readBody(from: request) ?? Data()
                XCTAssertTrue(body.range(of: pngPayload) != nil)
                let status = uploadContentTypes.count == 1 ? 401 : 200
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
            throw MockAPIURLProtocol.MockError.unhandled(url.path)
        }

        try await api.uploadPlaylistCover(playlistId: "pl-cover", imageData: pngPayload)

        XCTAssertEqual(loginCount, 2)
        XCTAssertEqual(uploadPaths, ["/api/playlist/pl-cover/image", "/api/playlist/pl-cover/image"])
        XCTAssertEqual(uploadContentTypes.count, 2)
        XCTAssertTrue(uploadContentTypes[0].hasPrefix("multipart/form-data; boundary="))
        XCTAssertEqual(uploadContentTypes[0], uploadContentTypes[1])
    }

    private static func readBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read > 0 { data.append(buffer, count: read) } else { break }
        }
        return data
    }

    private func handleLoginRequest(url: URL, count: inout Int) -> (HTTPURLResponse, Data) {
        count += 1
        let tokenString = count == 1 ? "stale-jwt-token" : "fresh-jwt-token"
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data("{\"token\":\"\(tokenString)\",\"username\":\"admin\",\"isAdmin\":true}".utf8))
    }

    private func handlePlaylistRequest(
        url: URL,
        header: String?,
        count: inout Int
    ) -> (HTTPURLResponse, Data) {
        count += 1
        if count == 1 {
            XCTAssertEqual(header, "Bearer stale-jwt-token")
            let response = HTTPURLResponse(
                url: url,
                statusCode: 401,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data())
        }
        XCTAssertEqual(header, "Bearer fresh-jwt-token")
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: [
                "Content-Type": "application/json",
                "x-nd-authorization": "Bearer rotated-jwt-token"
            ]
        )!
        return (response, Data("{\"id\":\"pl-1\",\"name\":\"Smart Playlist\"}".utf8))
    }
}

private final class MockAPIURLProtocol: URLProtocol {
    enum MockError: Error {
        case badURL
        case missingHandler
        case unhandled(String)
    }

    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "mock.navidrome.test"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        do {
            guard let handler = Self.requestHandler else { throw MockError.missingHandler }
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
