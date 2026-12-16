import Foundation

struct HTTPTransport: Sendable {
    struct RequestOptions: Sendable {
        var maxAttempts: Int = 2
        var bypassCircuitBreaker: Bool = false
        var reportSuccess: Bool = true
        var ignoredFailureStatuses: Set<Int> = []
    }

    struct Response: Sendable {
        let data: Data
        let httpResponse: HTTPURLResponse?

        var contentType: String? {
            httpResponse?.value(forHTTPHeaderField: "Content-Type")
        }
    }

    struct ErrorAdapter: Sendable {
        let offlineError: @Sendable () -> Error
        let invalidResponseError: (@Sendable () -> Error)?
        let httpError: @Sendable (Int, Data) -> Error
        let httpStatus: @Sendable (Error) -> Int?
        let sanitizeError: @Sendable (Error) -> Error
    }

    let session: URLSession
    let hooks: TransportHooks
    let adapter: ErrorAdapter
    var requestDecorator: (@Sendable (inout URLRequest) -> Void)?
    var responseInspector: (@Sendable (HTTPURLResponse, Data) -> Error?)?

    func send(
        _ request: URLRequest,
        options: RequestOptions = RequestOptions()
    ) async throws -> Response {
        if !options.bypassCircuitBreaker, hooks.isCircuitOpen?() == true {
            throw adapter.offlineError()
        }
        let maxAttempts = effectiveMaxAttempts(for: request, requested: options.maxAttempts)
        for attempt in 1...maxAttempts {
            do {
                let response = try await performAttempt(request, ignoredStatuses: options.ignoredFailureStatuses)
                if options.reportSuccess {
                    hooks.onHealthEvent?(.success)
                }
                return response
            } catch {
                if attempt < maxAttempts && isRetryable(error: error) {
                    let delay = Double(attempt) * 0.3
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                let sanitized = adapter.sanitizeError(error)
                hooks.reportError(sanitized)
                throw sanitized
            }
        }
        preconditionFailure("maxAttempts is always >= 1")
    }

    private func performAttempt(
        _ request: URLRequest,
        ignoredStatuses: Set<Int>
    ) async throws -> Response {
        var prepared = request
        requestDecorator?(&prepared)
        let (data, response) = try await session.data(for: prepared)
        let httpResponse = response as? HTTPURLResponse
        if httpResponse == nil, let invalidResponseError = adapter.invalidResponseError {
            throw invalidResponseError()
        }
        if let httpResponse {
            if let overrideError = responseInspector?(httpResponse, data) {
                throw overrideError
            }
            let status = httpResponse.statusCode
            if !(200..<300).contains(status), !ignoredStatuses.contains(status) {
                throw adapter.httpError(status, data)
            }
        }
        return Response(data: data, httpResponse: httpResponse)
    }

    private func effectiveMaxAttempts(for request: URLRequest, requested: Int) -> Int {
        let method = (request.httpMethod ?? "GET").uppercased()
        guard method == "GET" || method == "HEAD" else { return 1 }
        return max(1, requested)
    }

    private func isRetryable(error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost:
                return true
            default:
                return false
            }
        }
        if let status = adapter.httpStatus(error) {
            return status == 502 || status == 503 || status == 504
        }
        return false
    }
}
