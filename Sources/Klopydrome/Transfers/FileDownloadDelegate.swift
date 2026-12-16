import Foundation
import NavidromeClient
import os

final class FileDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct State {
        var continuation: CheckedContinuation<(Int64, Int64), Error>?
        var pendingResult: Result<(Int64, Int64), Error>?
        var lastProgressUpdate = Date.distantPast
        var moveError: Error?
        var receivedBytes: Int64 = 0
        var expectedBytes: Int64 = -1
    }

    private let destination: URL
    private let isCancelled: @Sendable () -> Bool
    private let onProgress: @Sendable (Double) -> Void
    private let onBytes: (@Sendable (Int64, Int64) -> Void)?
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        destination: URL,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void,
        onBytes: (@Sendable (Int64, Int64) -> Void)?
    ) {
        self.destination = destination
        self.isCancelled = isCancelled
        self.onProgress = onProgress
        self.onBytes = onBytes
    }

    func start(task: URLSessionDownloadTask, continuation: CheckedContinuation<(Int64, Int64), Error>) {
        let earlyResult: Result<(Int64, Int64), Error>? = state.withLock { current in
            if let existing = current.pendingResult {
                current.pendingResult = nil
                return existing
            }
            current.continuation = continuation
            return nil
        }
        if let earlyResult {
            continuation.resume(with: earlyResult)
            return
        }
        task.resume()
    }

    private func finish(with result: Result<(Int64, Int64), Error>) {
        let cont: CheckedContinuation<(Int64, Int64), Error>? = state.withLock { current in
            if let existing = current.continuation {
                current.continuation = nil
                return existing
            }
            if current.pendingResult == nil {
                current.pendingResult = result
            }
            return nil
        }
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if isCancelled() {
            downloadTask.cancel()
            return
        }
        let shouldReportProgress: Double? = state.withLock { current in
            current.receivedBytes = totalBytesWritten
            current.expectedBytes = totalBytesExpectedToWrite
            guard totalBytesExpectedToWrite > 0 else { return nil }
            let progress = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            let now = Date()
            if progress == 1 || now.timeIntervalSince(current.lastProgressUpdate) >= 0.25 {
                current.lastProgressUpdate = now
                return progress
            }
            return nil
        }
        onBytes?(totalBytesWritten, totalBytesExpectedToWrite)
        if let shouldReportProgress { onProgress(shouldReportProgress) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse {
            if !(200..<300).contains(http.statusCode) {
                state.withLock { $0.moveError = SubsonicError.http(status: http.statusCode) }
                return
            }
            if http.mimeType?.lowercased().contains("html") == true {
                state.withLock { $0.moveError = SubsonicError.authRequired }
                return
            }
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            let size = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            let expected = downloadTask.response?.expectedContentLength ?? -1
            state.withLock { current in
                current.receivedBytes = max(current.receivedBytes, size)
                if expected > 0 { current.expectedBytes = expected }
            }
        } catch {
            state.withLock { $0.moveError = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let mapped: Error = (error as? URLError)?.code == .cancelled
                ? CancellationError()
                : SubsonicClient.redactCredentials(in: error)
            finish(with: .failure(mapped))
            return
        }
        let outcome: Result<(Int64, Int64), Error> = state.withLock { current in
            if let moveError = current.moveError { return .failure(moveError) }
            return .success((current.receivedBytes, current.expectedBytes))
        }
        finish(with: outcome)
    }
}
