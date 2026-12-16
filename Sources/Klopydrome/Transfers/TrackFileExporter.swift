import CoreTransferable
import Foundation
import NavidromeClient
import os

enum TrackFileExportError: Error, Equatable {
    case unavailable
}

final class TrackFileExporter: Sendable {
    struct Environment: Sendable {
        var cache: CacheManager?
        var client: SubsonicClient?
        var allowsNetworkRequests: Bool
        var configuredFormat: String?
        var maxBitRate: Int
        var metadataResolver: (@Sendable (String) async -> AudioTagMetadata?)?
    }

    static let shared = TrackFileExporter()
    static let defaultTTL: TimeInterval = 600

    static var exportRootDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("KlopydromeDragExports", isDirectory: true)
    }

    private let environment = OSAllocatedUnfairLock<Environment?>(initialState: nil)
    private let rootDirectory: URL
    private let ttl: TimeInterval

    init(
        rootDirectory: URL = TrackFileExporter.exportRootDirectory,
        ttl: TimeInterval = TrackFileExporter.defaultTTL
    ) {
        self.rootDirectory = rootDirectory
        self.ttl = ttl
    }

    func configure(environment: Environment) {
        self.environment.withLock { $0 = environment }
        let root = rootDirectory
        let maxAge = ttl
        Task.detached(priority: .utility) {
            Self.pruneExpiredDirectories(in: root, olderThan: maxAge)
        }
    }

    func updateEnvironment(_ environment: Environment) {
        self.environment.withLock { $0 = environment }
    }

    func clearEnvironment() {
        self.environment.withLock { $0 = nil }
    }

    func localCachedURL(for songID: String, info: TrackDragPayload.ExportInfo) -> URL? {
        guard let env = environment.withLock({ $0 }) else { return nil }
        return cachedFileURL(for: songID, info: info, env: env)
    }

    func downloadRemoteURL(for songID: String) -> URL? {
        guard let env = environment.withLock({ $0 }), env.allowsNetworkRequests else { return nil }
        return env.client?.downloadURL(songId: songID, maxBitRate: 0, format: "raw")
    }

    func downloadTrack(for payload: TrackDragPayload, to destinationURL: URL) async throws {
        guard payload.canExportSingleFile,
              let songID = payload.singleSongID,
              let remoteURL = downloadRemoteURL(for: songID) else {
            throw TrackFileExportError.unavailable
        }
        let env = environment.withLock { $0 }
        let metadata = await env?.metadataResolver?(songID)
        let cookieHeader = env?.client?.cookieHeader(for: remoteURL)
        try await TrackDownload.transferFile(
            remoteURL,
            to: destinationURL,
            cookieHeader: cookieHeader,
            metadata: metadata
        )
    }

    private func cachedFileURL(
        for songID: String,
        info: TrackDragPayload.ExportInfo,
        env: Environment
    ) -> URL? {
        guard let cache = env.cache else { return nil }
        let minBytes = AppState.minimumExpectedCacheBytes(duration: info.duration)
        let preferredFormat: String? = {
            if let format = env.configuredFormat?.trimmingCharacters(in: .whitespacesAndNewlines), !format.isEmpty {
                return format
            }
            return env.maxBitRate > 0 ? "mp3" : nil
        }()
        let suffixes = AppState.candidateStreamSuffixes(preferred: [preferredFormat], songSuffix: info.suffix)
        for suffix in suffixes {
            let key = CacheManager.streamKey(songId: songID, suffix: suffix)
            let url = cache.fileURL(for: .streams, key: key)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
               size >= minBytes {
                return url
            }
        }
        return nil
    }

    static func pruneExpiredDirectories(in root: URL, olderThan maxAge: TimeInterval) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-maxAge)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: entry)
            }
        }
    }
}
