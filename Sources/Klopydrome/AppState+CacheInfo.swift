import Foundation
import NavidromeClient

extension AppState {

    func applyCacheLimits() async {
        guard let cache else { return }
        var limits = await cache.limits
        var stream = serverConfig.streamCacheLimitBytes ?? limits.maxStreamsBytes
        if let total = serverConfig.totalCacheLimitBytes, stream > total { stream = total }
        limits.maxStreamsBytes = stream
        if let value = serverConfig.totalCacheLimitBytes { limits.maxTotalBytes = value }
        await cache.setLimits(limits)
        if cachedStreamKeysSeeded {
            let onDisk = Set(await cache.fileKeys(for: .streams))
            cachedStreamKeys = onDisk
        }
    }

    func ensureCachedStreamKeysSeeded() {
        guard !cachedStreamKeysSeeded, seedCachedStreamKeysTask == nil, cache != nil else { return }
        seedCachedStreamKeysTask = Task { [weak self] in
            await self?.runSeedCachedStreamKeys()
        }
    }

    func seedCachedStreamKeys() async {
        guard !cachedStreamKeysSeeded else { return }
        if seedCachedStreamKeysTask == nil {
            ensureCachedStreamKeysSeeded()
        }
        await seedCachedStreamKeysTask?.value
    }

    private func runSeedCachedStreamKeys() async {
        defer { seedCachedStreamKeysTask = nil }
        guard !cachedStreamKeysSeeded, let cache else { return }
        let epoch = activeSessionEpoch
        let keys = await cache.fileKeys(for: .streams)
        let streamsDir = cache.directory(for: .streams)
        let activeURL = automaticPlaybackRecording?.temporaryURL
        let staleCutoff = Date().addingTimeInterval(-60)

        let validKeys = await Task.detached(priority: .utility) {
            var valid: [String] = []
            valid.reserveCapacity(keys.count)
            for key in keys {
                let url = streamsDir.appendingPathComponent(key)
                if AudioFileValidator.isValidAudioFile(at: url) {
                    valid.append(key)
                } else {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            Self.pruneStaleRecordings(
                streamsDirectory: streamsDir,
                activeURL: activeURL,
                olderThan: staleCutoff
            )
            return valid
        }.value

        guard !Task.isCancelled, activeSessionEpoch == epoch, self.cache === cache else { return }
        cachedStreamKeys.formUnion(validKeys)
        cachedStreamKeysSeeded = true
    }

    private nonisolated static func pruneStaleRecordings(
        streamsDirectory: URL,
        activeURL: URL?,
        olderThan cutoff: Date
    ) {
        let rootDir = streamsDirectory.deletingLastPathComponent()
        for folder in ["staging", "recording"] {
            let dir = rootDir.appendingPathComponent(folder, isDirectory: true)
            if let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey]
            ) {
                for file in files where file != activeURL {
                    let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    if let modified, modified >= cutoff { continue }
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    func resetCacheState() {
        seedCachedStreamKeysTask?.cancel()
        seedCachedStreamKeysTask = nil
        cachedStreamKeys = []
        cachedStreamKeysSeeded = false
    }

    func clearCache() async {
        cancelAutomaticPlaybackCache()
        seedCachedStreamKeysTask?.cancel()
        seedCachedStreamKeysTask = nil
        cachedStreamKeys = []
        cachedStreamKeysSeeded = true
        replaceDownloadedSongs([])
        await clearOfflineCatalog()
        CoverArtStore.shared.clearMemoryCache()
        clearInMemoryCaches()
        await smartPlaylistEngine?.clearCache()
        guard let cache else { return }
        await cache.clear()
    }

    func cacheSizeDescription() async -> String {
        guard let cache else { return "0 KB" }
        let bytes = await cache.totalBytesAsync()
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    func cacheSizeDescription(for kind: CacheKind) async -> String {
        guard let cache else { return "0 KB" }
        let bytes = await cache.bytesAsync(for: kind)
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
