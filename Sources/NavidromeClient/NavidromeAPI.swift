import Foundation

private struct NdLoginResponse: Decodable {
    let token: String
}

public struct NdPlaylist: Decodable, Sendable {
    public let id: String
    public let name: String?
    public let comment: String?
    public let ownerName: String?
    public let isPublic: Bool?
    public let sync: Bool?
    public let rules: NDJSON?

    private enum CodingKeys: String, CodingKey {
        case id, name, comment, ownerName, sync, rules
        case isPublic = "public"
    }
}

public indirect enum NDJSON: Codable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: NDJSON])
    case array([NDJSON])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let b = try? container.decode(Bool.self) { self = .bool(b) }
        else if let s = try? container.decode(String.self) { self = .string(s) }
        else if let d = try? container.decode(Double.self) { self = .number(d) }
        else if let arr = try? container.decode([NDJSON].self) { self = .array(arr) }
        else if let obj = try? container.decode([String: NDJSON].self) { self = .object(obj) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .object(let o): try container.encode(o)
        case .array(let a): try container.encode(a)
        case .null: try container.encodeNil()
        }
    }
}

public final class NavidromeAPI: @unchecked Sendable {
    public let baseURL: URL
    let session: URLSession
    private let ownsSession: Bool
    private let username: String
    private let password: String

    private let lock = NSLock()
    private let isSSO: Bool
    private let cookieJar: SSOSessionCookieJar?
    private var _token: String?
    private var _tokenGeneration: UInt64 = 0
    private var _loginTask: (id: UUID, task: Task<(token: String, generation: UInt64), Error>)?
    private let hooks = TransportHooks()
    private let transport: HTTPTransport

    public var token: String? {
        lock.lock()
        defer { lock.unlock() }
        return _token
    }

    public var onHealthEvent: (@Sendable (TransportHealthEvent) -> Void)? {
        get { hooks.onHealthEvent }
        set { hooks.onHealthEvent = newValue }
    }

    public var isCircuitOpen: (@Sendable () -> Bool)? {
        get { hooks.isCircuitOpen }
        set { hooks.isCircuitOpen = newValue }
    }

    public init(
        baseURL: URL,
        username: String,
        password: String,
        ssoCredentials: SSOSessionCredentials? = nil,
        cookieJar: SSOSessionCookieJar? = nil,
        session: URLSession? = nil,
        userAgent: String = "Klopydrome/1.16.1"
    ) {
        self.baseURL = baseURL
        self.ownsSession = session == nil
        self.username = username
        self.password = password
        let resolvedJar = cookieJar ?? ssoCredentials.map { SSOSessionCookieJar(serverURL: baseURL, credentials: $0) }
        self.cookieJar = resolvedJar
        self.isSSO = ssoCredentials != nil || cookieJar != nil
        self._token = ssoCredentials?.jwtToken ?? cookieJar?.snapshot().jwtToken
        let resolvedSession = session ?? TransportHooks.makeDefaultSession(userAgent: userAgent)
        self.session = resolvedSession
        let transportHooks = SSOSessionCookieJar.makeHTTPTransportHooks(
            jar: resolvedJar,
            isSSO: isSSO,
            expectedHost: baseURL.host,
            authError: { NavidromeAPIError.unauthorized }
        )
        self.transport = HTTPTransport(
            session: resolvedSession,
            hooks: hooks,
            adapter: HTTPTransport.ErrorAdapter(
                offlineError: { NavidromeAPIError.offline },
                invalidResponseError: { NavidromeAPIError.invalidResponse },
                httpError: { status, data in
                    NavidromeAPIError.http(statusCode: status, message: NavidromeAPI.extractErrorMessage(from: data))
                },
                httpStatus: { error in
                    if case NavidromeAPIError.http(let status, _) = error { return status }
                    return nil
                },
                sanitizeError: { $0 }
            ),
            requestDecorator: transportHooks.decorator,
            responseInspector: transportHooks.inspector
        )
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    public func login() async throws {
        _ = try await acquireTokenSnapshot()
    }

    private func acquireTokenSnapshot() async throws -> (token: String, generation: UInt64) {
        if let existing = tokenSnapshot() { return existing }
        if isSSO {
            let error = NavidromeAPIError.unauthorized
            hooks.reportError(error)
            throw error
        }
        if isCircuitOpen?() == true { throw NavidromeAPIError.offline }
        let task = acquireLoginTask()
        return try await task.value
    }

    private func acquireLoginTask() -> Task<(token: String, generation: UInt64), Error> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = _loginTask { return existing.task }
        let taskID = UUID()
        let task = Task<(token: String, generation: UInt64), Error> { [self] in
            defer { self.clearLoginTask(id: taskID) }
            return try await self.performLogin()
        }
        _loginTask = (taskID, task)
        return task
    }

    private func clearLoginTask(id: UUID) {
        lock.lock()
        if _loginTask?.id == id {
            _loginTask = nil
        }
        lock.unlock()
    }

    private func performLogin() async throws -> (token: String, generation: UInt64) {
        if let existing = tokenSnapshot() { return existing }
        var lastTransportError: Error?
        var sawAuthFailure = false
        var sawNotFound = false

        for endpoint in ["auth/login", "api/authenticate"] {
            if Task.isCancelled { throw CancellationError() }
            switch await attemptLogin(endpoint: endpoint) {
            case .succeeded(let freshToken):
                let snapshot = completeLogin(with: freshToken)
                onHealthEvent?(.success)
                return snapshot
            case .authRejected:
                sawAuthFailure = true
            case .transportFailed(let error):
                lastTransportError = error
            case .notFound:
                sawNotFound = true
                continue
            }
            if sawAuthFailure || lastTransportError != nil {
                break
            }
        }

        if let lastTransportError, !sawAuthFailure {
            hooks.reportError(lastTransportError)
            throw lastTransportError
        }
        if sawNotFound && !sawAuthFailure {
            let error = NavidromeAPIError.http(statusCode: 404, message: nil)
            hooks.reportError(error)
            throw error
        }
        let error = NavidromeAPIError.unauthorized
        hooks.reportError(error)
        throw error
    }

    private enum LoginAttemptResult {
        case succeeded(String)
        case authRejected
        case notFound
        case transportFailed(Error)
    }

    private func attemptLogin(endpoint: String) async -> LoginAttemptResult {
        let url = baseURL.appendingPathComponent(endpoint)
        do {
            let body = try JSONEncoder().encode(["username": username, "password": password])
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .transportFailed(NavidromeAPIError.invalidResponse)
            }
            if (200..<300).contains(http.statusCode) {
                if TransportErrorClassifier.isProxyErrorHTML(data, contentType: http.value(forHTTPHeaderField: "Content-Type")) {
                    return .transportFailed(NavidromeAPIError.http(statusCode: 502, message: nil))
                }
                let login = try JSONDecoder().decode(NdLoginResponse.self, from: data)
                return .succeeded(login.token)
            }
            if http.statusCode == 401 || http.statusCode == 403 { return .authRejected }
            if http.statusCode == 404 { return .notFound }
            let message = Self.extractErrorMessage(from: data)
            return .transportFailed(NavidromeAPIError.http(statusCode: http.statusCode, message: message))
        } catch {
            return .transportFailed(error)
        }
    }

    private func completeLogin(with newToken: String) -> (token: String, generation: UInt64) {
        lock.lock()
        _token = newToken
        _tokenGeneration &+= 1
        let snapshot = (newToken, _tokenGeneration)
        lock.unlock()
        cookieJar?.updateJWT(newToken)
        return snapshot
    }

    private func tokenSnapshot() -> (token: String, generation: UInt64)? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = _token, !current.isEmpty else { return nil }
        return (current, _tokenGeneration)
    }

    private func invalidateToken(ifMatching generation: UInt64) {
        lock.lock()
        if _tokenGeneration == generation {
            _token = nil
            _tokenGeneration &+= 1
        }
        lock.unlock()
    }

    private func rotateToken(_ rotated: String, expectedGeneration: UInt64) {
        lock.lock()
        if _tokenGeneration == expectedGeneration {
            _token = rotated
            _tokenGeneration &+= 1
        }
        lock.unlock()
    }
}

private struct NdPlaylistPayload: Encodable {
    let name: String?
    let comment: String?
    let isPublic: Bool?
    let rules: NDJSON?

    private enum CodingKeys: String, CodingKey {
        case name, comment, rules
        case isPublic = "public"
    }
}

private struct NdSharePayload: Encodable {
    let resourceIds: String
    let description: String?
    let expiresAt: String?
    let downloadable: Bool
}

private struct NdMoveTrackPayload: Encodable {
    let insertBefore: String

    private enum CodingKeys: String, CodingKey {
        case insertBefore = "insert_before"
    }
}

extension NavidromeAPI {
    public func getPlaylist(id: String) async throws -> NdPlaylist {
        try await request(segments: ["api", "playlist", id], method: "GET")
    }

    private func encodeBody<T: Encodable>(_ payload: T) throws -> Data {
        guard let data = try? JSONEncoder().encode(payload) else {
            throw NavidromeAPIError.invalidRequest
        }
        return data
    }

    public func updatePlaylist(id: String, name: String? = nil, comment: String? = nil,
                               isPublic: Bool? = nil, rules: NDJSON? = nil) async throws {
        let data = try encodeBody(NdPlaylistPayload(name: name, comment: comment, isPublic: isPublic, rules: rules))
        _ = try await send(segments: ["api", "playlist", id], method: "PUT", body: data)
    }

    @discardableResult
    public func createPlaylist(name: String, comment: String? = nil,
                               isPublic: Bool? = nil, rules: NDJSON? = nil) async throws -> NdPlaylist {
        let data = try encodeBody(NdPlaylistPayload(name: name, comment: comment, isPublic: isPublic, rules: rules))
        let (responseData, _) = try await send(segments: ["api", "playlist"], method: "POST", body: data)
        return try JSONDecoder().decode(NdPlaylist.self, from: responseData)
    }

    @discardableResult
    public func createShare(resourceIds: [String], description: String? = nil,
                            expiresAt: Date? = nil, downloadable: Bool = false) async throws -> NdShare {
        let payload = NdSharePayload(
            resourceIds: resourceIds.joined(separator: ","),
            description: (description?.isEmpty == false) ? description : nil,
            expiresAt: expiresAt.map { $0.formatted(.iso8601) },
            downloadable: downloadable
        )
        let (responseData, _) = try await send(segments: ["api", "share"], method: "POST", body: try encodeBody(payload))
        return try JSONDecoder().decode(NdShare.self, from: responseData)
    }

    public func movePlaylistTrack(playlistId: String, fromIndex: Int, toIndex: Int) async throws {
        let oneBasedFrom = fromIndex + 1
        let oneBasedTo = toIndex + 1
        let data = try encodeBody(NdMoveTrackPayload(insertBefore: "\(oneBasedTo)"))
        _ = try await send(
            segments: ["api", "playlist", playlistId, "tracks", "\(oneBasedFrom)"],
            method: "PUT",
            body: data
        )
    }

    public func uploadPlaylistCover(playlistId: String, imageData: Data) async throws {
        let boundary = "SubsonicMultipartBoundary\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"image\"; filename=\"cover.png\"\r\n".utf8))
        body.append(Data("Content-Type: image/png\r\n\r\n".utf8))
        body.append(imageData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        _ = try await send(
            segments: ["api", "playlist", playlistId, "image"],
            method: "POST",
            body: body,
            contentType: "multipart/form-data; boundary=\(boundary)"
        )
    }

    private func request<T: Decodable>(segments: [String], method: String) async throws -> T {
        let (data, _) = try await send(segments: segments, method: method, body: nil)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func send(
        segments: [String],
        method: String,
        body: Data?,
        contentType: String = "application/json",
        isRetry: Bool = false
    ) async throws -> (Data, HTTPURLResponse) {
        let snapshot = try await acquireTokenSnapshot()
        let url = buildURL(segments: segments)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(snapshot.token)", forHTTPHeaderField: "X-ND-Authorization")
        if let body {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let options = HTTPTransport.RequestOptions(
            maxAttempts: 2,
            reportSuccess: false,
            ignoredFailureStatuses: isRetry ? [] : [401]
        )
        let response = try await transport.send(request, options: options)
        guard let http = response.httpResponse else {
            throw NavidromeAPIError.invalidResponse
        }
        if http.statusCode == 401 && !isRetry {
            invalidateToken(ifMatching: snapshot.generation)
            return try await send(
                segments: segments,
                method: method,
                body: body,
                contentType: contentType,
                isRetry: true
            )
        }
        applyRotatedToken(from: http, expectedGeneration: snapshot.generation)
        if TransportErrorClassifier.isProxyErrorHTML(response.data, contentType: response.contentType) {
            let error = NavidromeAPIError.http(statusCode: 502, message: nil)
            hooks.reportError(error)
            throw error
        }
        onHealthEvent?(.success)
        return (response.data, http)
    }

    private func applyRotatedToken(from http: HTTPURLResponse, expectedGeneration: UInt64) {
        guard let rotatedHeader = http.value(forHTTPHeaderField: "x-nd-authorization") else { return }
        let trimmed = rotatedHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.lowercased().hasPrefix("bearer ")
            ? String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        if !stripped.isEmpty {
            rotateToken(stripped, expectedGeneration: expectedGeneration)
            cookieJar?.updateJWT(stripped)
        }
    }

    private static let pathSegmentAllowed = CharacterSet.urlPathAllowed
        .subtracting(CharacterSet(charactersIn: "/?#"))

    private func buildURL(segments: [String]) -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return segments.reduce(baseURL) { $0.appendingPathComponent($1) }
        }
        let encoded = segments.map {
            $0.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? $0
        }
        let existing = components.percentEncodedPath
        let prefix = existing.hasSuffix("/") ? String(existing.dropLast()) : existing
        components.percentEncodedPath = prefix + "/" + encoded.joined(separator: "/")
        return components.url ?? segments.reduce(baseURL) { $0.appendingPathComponent($1) }
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? String, !error.isEmpty { return error }
            if let msg = json["message"] as? String, !msg.isEmpty { return msg }
        }
        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty, text.count < 300, !text.hasPrefix("<") { return text }
        return nil
    }
}

public struct NdShare: Decodable, Sendable {
    public let id: String
    public let description: String?
    public let downloadable: Bool?
    public let resourceType: String?
    public let contents: String?
}

public enum NavidromeAPIError: LocalizedError, Sendable {
    case invalidRequest, invalidResponse, unauthorized, offline
    case http(statusCode: Int, message: String? = nil)

    public var errorDescription: String? {
        switch self {
        case .invalidRequest: return NSLocalizedString("Couldn't build the request.", comment: "NavidromeAPIError")
        case .invalidResponse: return NSLocalizedString("Unexpected server response.", comment: "NavidromeAPIError")
        case .unauthorized: return NSLocalizedString("Couldn't sign in to the server.", comment: "NavidromeAPIError")
        case .offline: return NSLocalizedString("Server is currently offline.", comment: "NavidromeAPIError")
        case .http(let code, let message):
            if let message, !message.isEmpty { return message }
            return String(format: NSLocalizedString("Server error (HTTP %lld).", comment: "NavidromeAPIError"), code)
        }
    }
}