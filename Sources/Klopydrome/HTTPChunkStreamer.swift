import Foundation
import NavidromeClient

enum HTTPChunkStreamer {

    enum Chunk: Sendable {
        case head(expectedContentLength: Int64)
        case body(Data)
    }

    private static let coordinator = Coordinator()

    static func chunks(from url: URL) -> AsyncThrowingStream<Chunk, Error> {
        coordinator.stream(for: url)
    }

    private final class StreamBuffer: @unchecked Sendable {
        private static let highWaterBytes = 4 * 1024 * 1024
        private static let lowWaterBytes = 1 * 1024 * 1024

        private let lock = NSLock()
        private let task: URLSessionDataTask
        private var queue: [Chunk] = []
        private var headIndex = 0
        private var bufferedBytes = 0
        private var isSuspended = false
        private var isFinished = false
        private var failure: Error?
        private var waiter: CheckedContinuation<Chunk?, Error>?

        private let onCancel: @Sendable () -> Void

        init(task: URLSessionDataTask, onCancel: @escaping @Sendable () -> Void) {
            self.task = task
            self.onCancel = onCancel
        }

        deinit {
            let needsCancel = lock.withLock { !isFinished }
            if needsCancel {
                task.cancel()
                onCancel()
            }
        }

        func push(_ chunk: Chunk) {
            var shouldSuspend = false
            var continuationToResume: CheckedContinuation<Chunk?, Error>?
            lock.lock()
            if isFinished {
                lock.unlock()
                return
            }
            if let existing = waiter {
                waiter = nil
                continuationToResume = existing
            } else {
                queue.append(chunk)
                if case .body(let data) = chunk {
                    bufferedBytes += data.count
                    if bufferedBytes >= Self.highWaterBytes && !isSuspended {
                        isSuspended = true
                        shouldSuspend = true
                    }
                }
            }
            lock.unlock()

            continuationToResume?.resume(returning: chunk)
            if shouldSuspend {
                task.suspend()
            }
        }

        func finish(throwing error: Error? = nil) {
            var continuationToResume: CheckedContinuation<Chunk?, Error>?
            lock.lock()
            if !isFinished {
                isFinished = true
                failure = error
                if let existing = waiter {
                    waiter = nil
                    continuationToResume = existing
                }
            }
            lock.unlock()

            if let continuationToResume {
                if let error {
                    continuationToResume.resume(throwing: error)
                } else {
                    continuationToResume.resume(returning: nil)
                }
            }
        }

        func cancel() {
            task.cancel()
            finish(throwing: CancellationError())
        }

        func next() async throws -> Chunk? {
            try await withCheckedThrowingContinuation { continuation in
                var immediate: Result<Chunk?, Error>?
                var shouldResumeTask = false

                lock.lock()
                if headIndex < queue.count {
                    let chunk = queue[headIndex]
                    headIndex += 1
                    if headIndex >= 32 && headIndex * 2 >= queue.count {
                        queue.removeFirst(headIndex)
                        headIndex = 0
                    }
                    if case .body(let data) = chunk {
                        bufferedBytes = max(0, bufferedBytes - data.count)
                        if isSuspended && bufferedBytes <= Self.lowWaterBytes {
                            isSuspended = false
                            shouldResumeTask = true
                        }
                    }
                    immediate = .success(chunk)
                } else if isFinished {
                    if let failure {
                        immediate = .failure(failure)
                    } else {
                        immediate = .success(nil)
                    }
                } else {
                    waiter = continuation
                }
                lock.unlock()

                if shouldResumeTask {
                    task.resume()
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        }
    }

    private final class Coordinator: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private var session: URLSession!
        private let lock = NSLock()
        private var streams: [Int: StreamBuffer] = [:]

        override init() {
            super.init()
            let config = URLSessionConfiguration.default
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 3600
            config.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        }

        func stream(for url: URL) -> AsyncThrowingStream<Chunk, Error> {
            let task = session.dataTask(with: url)
            let taskID = task.taskIdentifier
            let buffer = StreamBuffer(task: task) { [weak self] in
                _ = self?.removeStream(for: taskID)
            }

            lock.lock()
            streams[taskID] = buffer
            lock.unlock()

            task.resume()

            return AsyncThrowingStream {
                try await withTaskCancellationHandler {
                    try await buffer.next()
                } onCancel: { [weak self] in
                    _ = self?.removeStream(for: taskID)
                    buffer.cancel()
                }
            }
        }

        private func removeStream(for taskID: Int) -> StreamBuffer? {
            lock.lock()
            defer { lock.unlock() }
            return streams.removeValue(forKey: taskID)
        }

        private func streamBuffer(for taskID: Int) -> StreamBuffer? {
            lock.lock()
            defer { lock.unlock() }
            return streams[taskID]
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let buffer = streamBuffer(for: dataTask.taskIdentifier) else {
                completionHandler(.cancel)
                return
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                _ = removeStream(for: dataTask.taskIdentifier)
                buffer.finish(throwing: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }
            buffer.push(.head(expectedContentLength: response.expectedContentLength))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let buffer = streamBuffer(for: dataTask.taskIdentifier) else { return }
            buffer.push(.body(data))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let buffer = removeStream(for: task.taskIdentifier) else { return }
            buffer.finish(throwing: error)
        }
    }
}
