import Foundation

public enum TransportFailureKind: Equatable, Sendable {
    case noNetwork
    case serverUnreachable
    case serverError(Int)
    case authFailure
    case clientError
    case cancelled
}

public enum TransportHealthEvent: Equatable, Sendable {
    case success
    case failure(TransportFailureKind, message: String?)
}

final class TransportHooks: @unchecked Sendable {
    private let lock = NSLock()
    private var _onHealthEvent: (@Sendable (TransportHealthEvent) -> Void)?
    private var _isCircuitOpen: (@Sendable () -> Bool)?

    var onHealthEvent: (@Sendable (TransportHealthEvent) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onHealthEvent
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _onHealthEvent = newValue
        }
    }

    var isCircuitOpen: (@Sendable () -> Bool)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _isCircuitOpen
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _isCircuitOpen = newValue
        }
    }

    func reportError(_ error: Error) {
        let kind = TransportErrorClassifier.classify(error)
        guard kind != .cancelled else { return }
        onHealthEvent?(.failure(kind, message: error.localizedDescription))
    }

    static func makeDefaultSession(
        userAgent: String,
        timeout: TimeInterval = 15,
        resourceTimeout: TimeInterval? = nil
    ) -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = timeout
        if let resourceTimeout {
            configuration.timeoutIntervalForResource = resourceTimeout
        }
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        return URLSession(configuration: configuration)
    }
}

public enum TransportErrorClassifier {
    public static func classify(_ error: Error) -> TransportFailureKind {
        if error is CancellationError {
            return .cancelled
        }
        if let urlError = error as? URLError {
            return classifyURLError(urlError)
        }
        if let subsonicError = error as? SubsonicError {
            return classifySubsonicError(subsonicError)
        }
        if let apiError = error as? NavidromeAPIError {
            return classifyNavidromeAPIError(apiError)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return classifyURLError(URLError(URLError.Code(rawValue: nsError.code)))
        }
        return .clientError
    }

    public static func isProxyErrorHTML(_ data: Data, contentType: String? = nil) -> Bool {
        let contentTypeIsHTML = contentType?.lowercased().contains("text/html") == true
        guard !data.isEmpty else { return contentTypeIsHTML }
        let prefixBytes = [UInt8](data.prefix(256))
        guard let decoded = String(bytes: prefixBytes, encoding: .utf8)
                ?? String(bytes: prefixBytes, encoding: .isoLatin1) else {
            return false
        }
        let prefix = decoded
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if prefix.hasPrefix("<?xml") || prefix.hasPrefix("<subsonic-response") {
            return false
        }
        if contentTypeIsHTML {
            return true
        }
        return prefix.hasPrefix("<!doctype html") ||
            prefix.hasPrefix("<html") ||
            prefix.hasPrefix("<head") ||
            prefix.hasPrefix("<body")
    }

    private static func classifyURLError(_ error: URLError) -> TransportFailureKind {
        switch error.code {
        case .cancelled:
            return .cancelled
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return .noNetwork
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .cannotLoadFromNetwork, .badServerResponse:
            return .serverUnreachable
        default:
            return .clientError
        }
    }

    private static func classifySubsonicError(_ error: SubsonicError) -> TransportFailureKind {
        switch error {
        case .offline:
            return .cancelled
        case .authRequired:
            return .authFailure
        case .http(let status):
            return classifyHTTPStatus(status)
        case .server(let code, _):
            if [40, 41, 42, 43, 44].contains(code) {
                return .authFailure
            }
            return .clientError
        case .decoding(let description):
            if description.lowercased().contains("<html") || description.lowercased().contains("<!doctype html") {
                return .serverError(502)
            }
            return .clientError
        case .invalidURL, .insecureConnection:
            return .clientError
        }
    }

    private static func classifyNavidromeAPIError(_ error: NavidromeAPIError) -> TransportFailureKind {
        switch error {
        case .offline:
            return .cancelled
        case .unauthorized:
            return .authFailure
        case .http(let statusCode, _):
            return classifyHTTPStatus(statusCode)
        case .invalidResponse:
            return .serverUnreachable
        case .invalidRequest:
            return .clientError
        }
    }

    public static func classifyHTTPStatus(_ status: Int) -> TransportFailureKind {
        switch status {
        case 401:
            return .authFailure
        case 501, 505:
            return .clientError
        case 500...599:
            return .serverError(status)
        default:
            return .clientError
        }
    }
}
