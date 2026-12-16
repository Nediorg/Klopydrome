import Foundation
import CryptoKit

public enum AuthMode: String, Codable, CaseIterable, Sendable {
    case token
    case passwordMD5
    case sso
}

public struct SubsonicConfig: Equatable, Sendable {
    public var baseURL: URL
    public var username: String
    public var password: String
    public var authMode: AuthMode
    public var ssoCredentials: SSOSessionCredentials?
    public var clientName: String
    public var apiVersion: String

    public init(baseURL: URL, username: String, password: String,
                authMode: AuthMode = .token,
                ssoCredentials: SSOSessionCredentials? = nil,
                clientName: String = "Klopydrome",
                apiVersion: String = "1.16.1") {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.authMode = authMode
        self.ssoCredentials = ssoCredentials
        self.clientName = clientName
        self.apiVersion = apiVersion
    }
}

public final class SubsonicClient: @unchecked Sendable {
    public let config: SubsonicConfig
    let session: URLSession
    private let ownsSession: Bool
    private var sessionSalt: String
    private var sessionToken: String
    private var _cachedAuthItems: [URLQueryItem] = []
    private var _supportedExtensions: Set<String> = []
    private var _extensionVersions: [String: Set<Int>] = [:]
    private var _serverType: String?
    private var _serverVersion: String?
    private var _serverAPIVersion: String?
    private var _isOpenSubsonic: Bool?
    private let hooks = TransportHooks()
    private let transport: HTTPTransport
    public let cookieJar: SSOSessionCookieJar?
    private let stateLock = NSLock()

    public var onHealthEvent: (@Sendable (TransportHealthEvent) -> Void)? {
        get { hooks.onHealthEvent }
        set { hooks.onHealthEvent = newValue }
    }

    public var isCircuitOpen: (@Sendable () -> Bool)? {
        get { hooks.isCircuitOpen }
        set { hooks.isCircuitOpen = newValue }
    }

    public func setOnSSOCredentialsUpdated(_ handler: (@Sendable (SSOSessionCredentials) -> Void)?) {
        cookieJar?.setOnCredentialsUpdated(handler)
    }

    public func cookieHeader(for url: URL) -> String? {
        cookieJar?.cookieHeader(for: url)
    }

    public var supportedExtensions: Set<String> { stateLock.withLock { _supportedExtensions } }
    public var serverType: String? { stateLock.withLock { _serverType } }
    public var serverVersion: String? { stateLock.withLock { _serverVersion } }
    public var serverAPIVersion: String? { stateLock.withLock { _serverAPIVersion } }
    public var isOpenSubsonic: Bool? { stateLock.withLock { _isOpenSubsonic } }

    public func setSupportedExtensions(_ extensions: Set<String>) {
        stateLock.lock()
        defer { stateLock.unlock() }
        self._supportedExtensions = extensions
        self._extensionVersions = [:]
    }

    public func setOpenSubsonicExtensions(_ extensions: [OpenSubsonicExtension]) {
        stateLock.lock()
        defer { stateLock.unlock() }
        var names = Set<String>()
        var versions: [String: Set<Int>] = [:]
        for ext in extensions {
            names.insert(ext.name)
            versions[ext.name, default: []].formUnion(ext.versions)
        }
        self._supportedExtensions = names
        self._extensionVersions = versions
    }

    public func supportsExtension(_ name: String, version: Int = 1) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let versions = _extensionVersions[name] {
            return versions.contains(version)
        }
        return version == 1 && _supportedExtensions.contains(name)
    }

    public init(config: SubsonicConfig, session: URLSession? = nil) {
        self.config = config
        self.ownsSession = session == nil
        let jar = config.authMode == .sso
            ? config.ssoCredentials.map { SSOSessionCookieJar(serverURL: config.baseURL, credentials: $0) }
            : nil
        self.cookieJar = jar

        let (salt, token) = Self.resolveSessionTokenAndSalt(config: config)
        self.sessionSalt = salt
        self.sessionToken = token
        self._cachedAuthItems = Self.buildAuthQueryItems(config: config, salt: salt, token: token)

        let resolvedSession = session ?? TransportHooks.makeDefaultSession(
            userAgent: "\(config.clientName)/\(config.apiVersion)",
            resourceTimeout: 3600
        )
        self.session = resolvedSession
        let transportHooks = SSOSessionCookieJar.makeHTTPTransportHooks(
            jar: jar,
            isSSO: config.authMode == .sso,
            expectedHost: config.baseURL.host,
            authError: { SubsonicError.authRequired }
        )
        self.transport = HTTPTransport(
            session: resolvedSession,
            hooks: hooks,
            adapter: HTTPTransport.ErrorAdapter(
                offlineError: { SubsonicError.offline },
                invalidResponseError: nil,
                httpError: { status, _ in SubsonicError.http(status: status) },
                httpStatus: { error in
                    if case SubsonicError.http(let status) = error { return status }
                    return nil
                },
                sanitizeError: { SubsonicClient.redactCredentials(in: $0) }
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

    public func rotateSessionCredentials() {
        stateLock.lock()
        defer { stateLock.unlock() }
        if config.authMode == .sso, let latest = cookieJar?.snapshot() {
            sessionSalt = latest.subsonicSalt
            sessionToken = latest.subsonicToken
            _cachedAuthItems = Self.buildAuthQueryItems(
                config: config,
                salt: latest.subsonicSalt,
                token: latest.subsonicToken
            )
            return
        }
        let (salt, token) = Self.resolveSessionTokenAndSalt(config: config)
        sessionSalt = salt
        sessionToken = token
        _cachedAuthItems = Self.buildAuthQueryItems(config: config, salt: salt, token: token)
    }

    var authQueryItems: [URLQueryItem] {
        stateLock.withLock { _cachedAuthItems }
    }

    static func hexEncodedUTF8(_ string: String) -> String {
        string.utf8.map { String(format: "%02x", $0) }.joined()
    }

    static func md5Hex(_ string: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func randomSalt(length: Int) -> String {
        let letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        return String((0..<length).map { _ in letters.randomElement()! })
    }

    // MARK: - URL building

    func buildURL(endpoint: String, params: [URLQueryItem] = [], json: Bool = true) throws -> URL {
        var items = params
        items.append(contentsOf: authQueryItems)
        items.append(URLQueryItem(name: "v", value: config.apiVersion))
        items.append(URLQueryItem(name: "c", value: config.clientName))
        if json {
            items.append(URLQueryItem(name: "f", value: "json"))
        }
        let base = config.baseURL
            .appendingPathComponent("rest")
            .appendingPathComponent(endpoint)
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw SubsonicError.invalidURL
        }
        var mergedItems = components.queryItems ?? []
        mergedItems.append(contentsOf: items)
        components.percentEncodedQuery = Self.formURLEncodedQuery(mergedItems)
        guard let url = components.url else {
            throw SubsonicError.invalidURL
        }
        return url
    }

    // MARK: - HTTP

    private func reportHealth(_ event: TransportHealthEvent) {
        onHealthEvent?(event)
    }

    func requestData(
        endpoint: String,
        params: [URLQueryItem] = [],
        json: Bool = true,
        maxAttempts: Int = 2,
        reportSuccess: Bool = true
    ) async throws -> Data {
        let url = try buildURL(endpoint: endpoint, params: params, json: json)
        let request = URLRequest(url: url)
        let options = HTTPTransport.RequestOptions(maxAttempts: maxAttempts, reportSuccess: reportSuccess)
        return try await transport.send(request, options: options).data
    }

    func requestEnvelope(
        endpoint: String,
        params: [URLQueryItem] = [],
        maxAttempts: Int = 2,
        timeout: TimeInterval? = nil,
        bypassCircuitBreaker: Bool = false
    ) async throws -> SubsonicEnvelope {
        let url = try buildURL(endpoint: endpoint, params: params, json: true)
        var request = URLRequest(url: url)
        if let timeout {
            request.timeoutInterval = timeout
        }
        let options = HTTPTransport.RequestOptions(
            maxAttempts: maxAttempts,
            bypassCircuitBreaker: bypassCircuitBreaker,
            reportSuccess: false
        )
        let response = try await transport.send(request, options: options)
        return try decodeAndReportEnvelope(from: response.data, contentType: response.contentType)
    }

    func requestPostEnvelope(
        endpoint: String,
        params: [URLQueryItem] = [],
        bodyParams: [URLQueryItem] = []
    ) async throws -> SubsonicEnvelope {
        let url = try buildURL(endpoint: endpoint, params: params, json: true)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let bodyString = Self.formURLEncodedQuery(bodyParams)
        request.httpBody = bodyString.data(using: .utf8)
        let options = HTTPTransport.RequestOptions(maxAttempts: 1, reportSuccess: false)
        let response = try await transport.send(request, options: options)
        return try decodeAndReportEnvelope(from: response.data, contentType: response.contentType)
    }

    @discardableResult
    func requestFormOrGetEnvelope(
        endpoint: String,
        params: [URLQueryItem],
        maxAttempts: Int = 1
    ) async throws -> SubsonicEnvelope {
        if supportedExtensions.contains("formPost") {
            return try await requestPostEnvelope(endpoint: endpoint, bodyParams: params)
        }
        return try await requestEnvelope(endpoint: endpoint, params: params, maxAttempts: maxAttempts)
    }

    func decodeAndReportEnvelope(from data: Data, contentType: String? = nil) throws -> SubsonicEnvelope {
        do {
            let envelope = try decodeEnvelope(from: data)
            reportHealth(.success)
            return envelope
        } catch {
            if TransportErrorClassifier.isProxyErrorHTML(data, contentType: contentType) {
                if config.authMode == .sso {
                    let ssoError = SubsonicError.authRequired
                    reportHealth(.failure(.authFailure, message: ssoError.localizedDescription))
                    throw ssoError
                }
                reportHealth(.failure(.serverError(502), message: error.localizedDescription))
            } else {
                hooks.reportError(error)
            }
            throw error
        }
    }

    private func decodeEnvelope(from data: Data) throws -> SubsonicEnvelope {
        do {
            let response = try JSONDecoder().decode(SubsonicResponse.self, from: data)
            let envelope = response.subsonicResponse
            guard envelope.status == "ok" else {
                if let error = envelope.error {
                    throw SubsonicError.server(code: error.code, message: error.message ?? "")
                }
                throw SubsonicError.server(
                    code: 0,
                    message: "Server returned status '\(envelope.status)'."
                )
            }
            recordServerMetadata(from: envelope)
            return envelope
        } catch let error as SubsonicError {
            throw error
        } catch {
            let detail = SubsonicDecodingContext.describe(error, from: data)
            throw SubsonicError.decoding(description: detail)
        }
    }

    private func recordServerMetadata(from envelope: SubsonicEnvelope) {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let type = envelope.type, !type.isEmpty { _serverType = type }
        if let serverVersion = envelope.serverVersion, !serverVersion.isEmpty { _serverVersion = serverVersion }
        if let version = envelope.version, !version.isEmpty { _serverAPIVersion = version }
        if let openSubsonic = envelope.openSubsonic { _isOpenSubsonic = openSubsonic }
    }
}

extension SubsonicClient {
    private static let queryComponentAllowed = CharacterSet.urlQueryAllowed
        .subtracting(CharacterSet(charactersIn: "+;&=?#"))

    private static let sensitiveQueryKeys: Set<String> = ["u", "p", "t", "s", "apiKey"]

    static func formURLEncodedQuery(_ items: [URLQueryItem]) -> String {
        items.map { item in
            let encodedName = item.name.addingPercentEncoding(withAllowedCharacters: queryComponentAllowed) ?? item.name
            guard let value = item.value else { return encodedName }
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: queryComponentAllowed) ?? value
            return "\(encodedName)=\(encodedValue)"
        }.joined(separator: "&")
    }

    public static func redactCredentials(in error: Error) -> Error {
        redactNSError(error as NSError)
    }

    private static func redactNSError(_ nsError: NSError) -> NSError {
        var userInfo = nsError.userInfo
        var modified = false
        if let failingURL = userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           let redacted = redactURL(failingURL) {
            userInfo[NSURLErrorFailingURLErrorKey] = redacted
            modified = true
        }
        if let failingStr = userInfo[NSURLErrorFailingURLStringErrorKey] as? String,
           let url = URL(string: failingStr),
           let redacted = redactURL(url) {
            userInfo[NSURLErrorFailingURLStringErrorKey] = redacted.absoluteString
            modified = true
        }
        if let underlying = userInfo[NSUnderlyingErrorKey] as? NSError {
            let redactedUnderlying = redactNSError(underlying)
            if redactedUnderlying !== underlying {
                userInfo[NSUnderlyingErrorKey] = redactedUnderlying
                modified = true
            }
        }
        if let multiple = userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError] {
            var anyChanged = false
            let redactedList = multiple.map { item -> NSError in
                let redacted = redactNSError(item)
                if redacted !== item { anyChanged = true }
                return redacted
            }
            if anyChanged {
                userInfo[NSMultipleUnderlyingErrorsKey] = redactedList
                modified = true
            }
        }
        guard modified else { return nsError }
        return NSError(domain: nsError.domain, code: nsError.code, userInfo: userInfo)
    }

    private static func redactURL(_ url: URL) -> URL? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems, !items.isEmpty else {
            return nil
        }
        var changed = false
        let redactedItems = items.map { item -> URLQueryItem in
            if sensitiveQueryKeys.contains(item.name) {
                changed = true
                return URLQueryItem(name: item.name, value: "REDACTED")
            }
            return item
        }
        guard changed else { return nil }
        comps.queryItems = redactedItems
        return comps.url
    }
}

extension SubsonicClient {
    static func resolveSessionTokenAndSalt(config: SubsonicConfig) -> (salt: String, token: String) {
        if config.authMode == .sso {
            return (
                config.ssoCredentials?.subsonicSalt ?? "",
                config.ssoCredentials?.subsonicToken ?? ""
            )
        }
        let salt = randomSalt(length: 16)
        let token = md5Hex("\(config.password)\(salt)")
        return (salt, token)
    }

    static func buildAuthQueryItems(
        config: SubsonicConfig,
        salt: String,
        token: String
    ) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "u", value: config.username)]
        switch config.authMode {
        case .token:
            items.append(URLQueryItem(name: "t", value: token))
            items.append(URLQueryItem(name: "s", value: salt))
        case .passwordMD5:
            items.append(URLQueryItem(name: "p", value: "enc:\(hexEncodedUTF8(config.password))"))
        case .sso:
            if !token.isEmpty && !salt.isEmpty {
                items.append(URLQueryItem(name: "t", value: token))
                items.append(URLQueryItem(name: "s", value: salt))
            }
        }
        return items
    }
}