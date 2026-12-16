import Foundation

public struct SSOCookie: Codable, Equatable, Sendable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let expiresDate: Date?
    public let isSecure: Bool
    public let isHTTPOnly: Bool

    public init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresDate: Date? = nil,
        isSecure: Bool = false,
        isHTTPOnly: Bool = false
    ) {
        self.name = name
        self.value = value
        self.domain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.path = path.isEmpty ? "/" : path
        self.expiresDate = expiresDate
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }

    public init?(httpCookie: HTTPCookie) {
        let name = httpCookie.name
        guard !name.isEmpty else { return nil }
        self.init(
            name: name,
            value: httpCookie.value,
            domain: httpCookie.domain,
            path: httpCookie.path,
            expiresDate: httpCookie.expiresDate,
            isSecure: httpCookie.isSecure,
            isHTTPOnly: httpCookie.isHTTPOnly
        )
    }

    public func matches(url: URL, serverHost: String?, now: Date = Date()) -> Bool {
        guard let urlHost = url.host?.lowercased(),
              let expectedHost = serverHost?.lowercased(),
              urlHost == expectedHost else {
            return false
        }
        guard Self.host(urlHost, matchesCookieDomain: domain) else {
            return false
        }
        guard Self.requestPath(url.path, matchesCookiePath: path) else {
            return false
        }
        if let expiresDate, expiresDate <= now {
            return false
        }
        if isSecure, url.scheme?.lowercased() != "https" {
            return false
        }
        return true
    }

    public static func relevantCookies(
        from httpCookies: [HTTPCookie],
        for serverURL: URL,
        now: Date = Date()
    ) -> [SSOCookie] {
        guard let host = serverURL.host?.lowercased() else { return [] }
        return httpCookies.compactMap { cookie in
            if let expires = cookie.expiresDate, expires <= now {
                return nil
            }
            guard let converted = SSOCookie(httpCookie: cookie),
                  Self.host(host, matchesCookieDomain: converted.domain) else {
                return nil
            }
            return converted
        }
    }

    static func host(_ host: String, matchesCookieDomain cookieDomain: String) -> Bool {
        let normalizedHost = host.lowercased()
        let normalizedDomain = cookieDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedDomain.isEmpty else { return false }
        if normalizedDomain.hasPrefix(".") {
            let bare = String(normalizedDomain.dropFirst())
            guard !bare.isEmpty else { return false }
            return normalizedHost == bare || normalizedHost.hasSuffix(".\(bare)")
        }
        return normalizedHost == normalizedDomain
    }

    static func requestPath(_ requestPath: String, matchesCookiePath cookiePath: String) -> Bool {
        let normalizedRequest = requestPath.isEmpty ? "/" : requestPath
        let normalizedCookie = cookiePath.isEmpty ? "/" : cookiePath
        if normalizedRequest == normalizedCookie || normalizedCookie == "/" {
            return true
        }
        let prefix = normalizedCookie.hasSuffix("/") ? normalizedCookie : "\(normalizedCookie)/"
        return normalizedRequest.hasPrefix(prefix)
    }
}

public struct SSOSessionCredentials: Codable, Equatable, Sendable {
    public var username: String
    public var jwtToken: String?
    public var subsonicToken: String
    public var subsonicSalt: String
    public var cookies: [SSOCookie]
    public var updatedAt: Date

    public init(
        username: String,
        jwtToken: String?,
        subsonicToken: String,
        subsonicSalt: String,
        cookies: [SSOCookie] = [],
        updatedAt: Date = Date()
    ) {
        self.username = username
        self.jwtToken = jwtToken
        self.subsonicToken = subsonicToken
        self.subsonicSalt = subsonicSalt
        self.cookies = cookies
        self.updatedAt = updatedAt
    }

    public func cookieHeader(for url: URL, serverHost: String?, now: Date = Date()) -> String? {
        let matched = cookies
            .filter { $0.matches(url: url, serverHost: serverHost, now: now) }
            .sorted { $0.path.count > $1.path.count }
        guard !matched.isEmpty else { return nil }

        var seenNames = Set<String>()
        var pairs: [String] = []
        for cookie in matched where seenNames.insert(cookie.name).inserted {
            pairs.append("\(cookie.name)=\(cookie.value)")
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }
}

public final class SSOSessionCookieJar: @unchecked Sendable {
    private struct CookieKey: Hashable {
        let name: String
        let domain: String
        let path: String
    }

    private let lock = NSLock()
    private let serverHost: String?
    private var credentials: SSOSessionCredentials
    private var onCredentialsUpdated: (@Sendable (SSOSessionCredentials) -> Void)?

    public init(serverURL: URL, credentials: SSOSessionCredentials) {
        self.serverHost = serverURL.host?.lowercased()
        self.credentials = credentials
    }

    public func setOnCredentialsUpdated(_ handler: (@Sendable (SSOSessionCredentials) -> Void)?) {
        lock.lock()
        onCredentialsUpdated = handler
        lock.unlock()
    }

    public func snapshot() -> SSOSessionCredentials {
        lock.lock()
        defer { lock.unlock() }
        return credentials
    }

    public func cookieHeader(for url: URL, now: Date = Date()) -> String? {
        lock.lock()
        let current = credentials
        lock.unlock()
        return current.cookieHeader(for: url, serverHost: serverHost, now: now)
    }

    public func decorate(_ request: inout URLRequest) {
        guard let url = request.url,
              let header = cookieHeader(for: url),
              !header.isEmpty else {
            return
        }
        if let existing = request.value(forHTTPHeaderField: "Cookie"), !existing.isEmpty {
            request.setValue("\(existing); \(header)", forHTTPHeaderField: "Cookie")
        } else {
            request.setValue(header, forHTTPHeaderField: "Cookie")
        }
    }

    public func updateJWT(_ jwtToken: String) {
        let trimmed = jwtToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let updated: SSOSessionCredentials?
        let callback: (@Sendable (SSOSessionCredentials) -> Void)?
        lock.lock()
        if credentials.jwtToken == trimmed {
            updated = nil
            callback = nil
        } else {
            credentials.jwtToken = trimmed
            credentials.updatedAt = Date()
            updated = credentials
            callback = onCredentialsUpdated
        }
        lock.unlock()
        if let updated {
            callback?(updated)
        }
    }

    public func captureCookies(from response: HTTPURLResponse, now: Date = Date()) {
        guard let url = response.url,
              let expectedHost = serverHost,
              url.host?.lowercased() == expectedHost else {
            return
        }
        var headerFields: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            if let key = rawKey as? String, let value = rawValue as? String {
                headerFields[key] = value
            }
        }
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
        guard !parsed.isEmpty else { return }

        var changed = false
        let updated = withUpdatedCookies(
            parsed: parsed,
            expectedHost: expectedHost,
            now: now,
            changed: &changed
        )
        if let updated {
            let callback = lock.withLock { onCredentialsUpdated }
            callback?(updated)
        }
    }

    public static func makeHTTPTransportHooks(
        jar: SSOSessionCookieJar?,
        isSSO: Bool,
        expectedHost: String?,
        authError: @escaping @Sendable () -> Error
    ) -> (
        decorator: @Sendable (inout URLRequest) -> Void,
        inspector: @Sendable (HTTPURLResponse, Data) -> Error?
    ) {
        let normalizedHost = expectedHost?.lowercased()
        let decorator: @Sendable (inout URLRequest) -> Void = { request in
            jar?.decorate(&request)
        }
        let inspector: @Sendable (HTTPURLResponse, Data) -> Error? = { httpResponse, data in
            jar?.captureCookies(from: httpResponse)
            guard isSSO else { return nil }
            if let normalizedHost,
               let responseHost = httpResponse.url?.host?.lowercased(),
               responseHost != normalizedHost {
                return authError()
            }
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                return authError()
            }
            let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")
            if TransportErrorClassifier.isProxyErrorHTML(data, contentType: contentType) {
                return authError()
            }
            return nil
        }
        return (decorator, inspector)
    }

    private func withUpdatedCookies(
        parsed: [HTTPCookie],
        expectedHost: String,
        now: Date,
        changed: inout Bool
    ) -> SSOSessionCredentials? {
        lock.lock()
        defer { lock.unlock() }
        var byKey = Dictionary(
            uniqueKeysWithValues: credentials.cookies.map {
                (CookieKey(name: $0.name, domain: $0.domain, path: $0.path), $0)
            }
        )
        for httpCookie in parsed {
            guard let converted = SSOCookie(httpCookie: httpCookie),
                  SSOCookie.host(expectedHost, matchesCookieDomain: converted.domain) else {
                continue
            }
            let key = CookieKey(name: converted.name, domain: converted.domain, path: converted.path)
            if let expires = converted.expiresDate, expires <= now {
                if byKey.removeValue(forKey: key) != nil {
                    changed = true
                }
            } else if byKey[key] != converted {
                byKey[key] = converted
                changed = true
            }
        }
        guard changed else { return nil }
        credentials.cookies = Array(byKey.values).sorted {
            ($0.domain, $0.path, $0.name) < ($1.domain, $1.path, $1.name)
        }
        credentials.updatedAt = now
        return credentials
    }
}
