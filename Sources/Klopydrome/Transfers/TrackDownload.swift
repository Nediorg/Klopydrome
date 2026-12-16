import AppKit
import Foundation
import NavidromeClient
import os

enum TrackDownload {
    private static let disallowedFilenameCharacters = CharacterSet(charactersIn: "/\\:")
        .union(.controlCharacters)
    private static let maxFilenameUTF8Bytes = 255

    static func transfer(
        _ remoteURL: URL,
        to destinationURL: URL,
        cookieHeader: String? = nil,
        metadata: AudioTagMetadata? = nil
    ) async {
        do {
            try await transferFile(
                remoteURL,
                to: destinationURL,
                cookieHeader: cookieHeader,
                metadata: metadata
            )
        } catch {
            let safeError = SubsonicClient.redactCredentials(in: error)
            let log = Logger(subsystem: "app.klopydrome", category: "track-download")
            log.error("download failed: \(String(describing: safeError), privacy: .public)")
        }
    }

    static func transferFile(
        _ remoteURL: URL,
        to destinationURL: URL,
        cookieHeader: String? = nil,
        metadata: AudioTagMetadata? = nil
    ) async throws {
        let log = Logger(subsystem: "app.klopydrome", category: "track-download")
        let progress = Progress()
        progress.kind = .file
        progress.fileOperationKind = .downloading
        progress.fileURL = destinationURL
        progress.totalUnitCount = 0
        let cancelled = OSAllocatedUnfairLock<Bool>(initialState: false)
        progress.cancellationHandler = { cancelled.withLock { $0 = true } }

        let ext = destinationURL.pathExtension.isEmpty ? "tmp" : destinationURL.pathExtension
        let stagedURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: stagedURL) }

        progress.publish()
        defer { progress.unpublish() }
        log.info("download started → \(destinationURL.lastPathComponent, privacy: .public)")

        let receivedBytes: Int64
        do {
            receivedBytes = try await streamToFile(
                url: remoteURL,
                destination: stagedURL,
                cookieHeader: cookieHeader,
                minimumExpectedBytes: 1,
                validateAudioFile: true,
                isCancelled: { cancelled.withLock { $0 } },
                onProgress: { _ in },
                onBytes: { received, expected in
                    if expected > 0 && progress.totalUnitCount != expected {
                        progress.totalUnitCount = expected
                    }
                    progress.completedUnitCount = received
                }
            )
        } catch is CancellationError {
            throw URLError(.cancelled)
        }
        await injectMetadataIfNeeded(metadata, into: stagedURL, log: log)
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: stagedURL)
        } else {
            try fm.moveItem(at: stagedURL, to: destinationURL)
        }
        log.info("download finished: \(receivedBytes) bytes")
    }

    private static func injectMetadataIfNeeded(
        _ metadata: AudioTagMetadata?,
        into destinationURL: URL,
        log: Logger
    ) async {
        guard let metadata else { return }
        do {
            try await AudioMetadataWriter.inject(metadata, into: destinationURL)
        } catch {
            log.error("failed injecting metadata: \(String(describing: error), privacy: .public)")
        }
    }

    @discardableResult
    static func streamToFile(
        url: URL,
        destination: URL,
        cookieHeader: String? = nil,
        minimumExpectedBytes: Int64 = 4096,
        validateAudioFile: Bool = false,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: @escaping @Sendable (Double) -> Void,
        onBytes: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> Int64 {
        try Task.checkCancellation()
        if isCancelled() { throw CancellationError() }
        let delegate = FileDownloadDelegate(
            destination: destination,
            isCancelled: isCancelled,
            onProgress: onProgress,
            onBytes: onBytes
        )
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: url)
        if let cookieHeader, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let task = session.downloadTask(with: request)
        defer { session.finishTasksAndInvalidate() }

        let (received, expected) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }

        if isCancelled() { throw CancellationError() }
        let minRequired = expected > 0 ? expected : minimumExpectedBytes
        guard received >= minRequired else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if validateAudioFile, !AudioFileValidator.isValidAudioFile(at: destination) {
            throw CocoaError(.fileReadCorruptFile)
        }
        return received
    }

    static func savePanel(for song: SubsonicSong) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = "Save File As…".localized
        panel.message = "Choose a destination for the audio file.".localized
        panel.prompt = "Save".localized
        panel.nameFieldStringValue = filename(for: song)
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        return panel
    }

    static func filename(for song: SubsonicSong) -> String {
        if let sourceFilename = nonEmpty(song.path.map { URL(fileURLWithPath: $0).lastPathComponent }) {
            let sanitized = sanitizeFilename(sourceFilename)
            let url = URL(fileURLWithPath: sanitized)
            let ext = url.pathExtension
            if !ext.isEmpty {
                let stem = url.deletingPathExtension().lastPathComponent
                return boundedFilename(base: sanitizeFilename(stem), extension: ext)
            }
            return boundedFilename(base: sanitized, extension: fileExtension(for: song))
        }
        let sanitized = sanitizeFilename(fallbackFilename(for: song))
        return boundedFilename(base: sanitized, extension: fileExtension(for: song))
    }

    static func exportFilename(for song: SubsonicSong, fileExtension: String? = nil) -> String {
        let artist = song.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = song.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = artist.isEmpty ? title : "\(artist) - \(title)"
        let sanitizedBase = sanitizeFilename(base)
        let rawExt = (fileExtension ?? song.suffix ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sanitizedExt = rawExt.components(separatedBy: disallowedFilenameCharacters)
            .joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            .lowercased()
        let ext = sanitizedExt.isEmpty ? "mp3" : sanitizedExt
        return boundedFilename(base: sanitizedBase, extension: ext)
    }

    static func transcodeSettings(in config: ServerConfig) -> (format: String?, maxBitRate: Int)? {
        let format = config.format?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let hasFormat = !(format ?? "").isEmpty
        if !hasFormat, config.maxBitRate <= 0 { return nil }
        return (hasFormat ? format : nil, max(0, config.maxBitRate))
    }

    static func filename(_ filename: String, applyingFormat format: String?) -> String? {
        guard let trimmed = format?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        let url = URL(fileURLWithPath: filename)
        if url.pathExtension.lowercased() == trimmed { return nil }
        if url.pathExtension.isEmpty {
            return "\(filename).\(trimmed)"
        }
        return url.deletingPathExtension().appendingPathExtension(trimmed).lastPathComponent
    }

    static func originalFormatAccessory(transcodeAvailable: Bool) -> (container: NSView, checkbox: NSButton) {
        let checkbox = NSButton(checkboxWithTitle: "Save in original format".localized, target: nil, action: nil)
        checkbox.state = .on
        if !transcodeAvailable {
            checkbox.isEnabled = false
            checkbox.toolTip = "Configure the transcoding codec or bitrate in Settings.".localized
        }
        let size = checkbox.fittingSize
        let container = NSView(frame: NSRect(x: 0, y: 0, width: ceil(size.width) + 4, height: ceil(size.height) + 8))
        checkbox.frame = NSRect(x: 2, y: (container.frame.height - size.height) / 2, width: size.width, height: size.height)
        container.addSubview(checkbox)
        container.autoresizingMask = [.width]
        return (container, checkbox)
    }

    private static func fallbackFilename(for song: SubsonicSong) -> String {
        let artist = song.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = song.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return artist.isEmpty ? title : "\(artist) – \(title)"
    }

    private static func fileExtension(for song: SubsonicSong) -> String {
        let suffix = song.suffix?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return sanitizeFilename(suffix).isEmpty ? "audio" : sanitizeFilename(suffix)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func sanitizeFilename(_ filename: String) -> String {
        let replaced = filename.components(separatedBy: disallowedFilenameCharacters).joined(separator: "-")
        let trimmed = replaced
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop { $0 == "." }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "." || trimmed == ".." ? "track" : trimmed
    }

    private static func boundedFilename(base: String, extension ext: String) -> String {
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        let maxBaseBytes = max(1, maxFilenameUTF8Bytes - suffix.utf8.count)
        guard base.utf8.count > maxBaseBytes else { return "\(base)\(suffix)" }
        var out = String.UnicodeScalarView()
        var bytes = 0
        for scalar in base.unicodeScalars {
            let count = scalar.utf8.count
            if bytes + count > maxBaseBytes { break }
            out.append(scalar)
            bytes += count
        }
        let clipped = String(out).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(clipped.isEmpty ? "track" : clipped)\(suffix)"
    }
}
