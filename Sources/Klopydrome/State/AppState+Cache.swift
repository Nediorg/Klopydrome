import Foundation
import NavidromeClient

extension AppState {
    func candidateSuffixes(for song: SubsonicSong) -> [String] {
        var suffixes: [String] = []
        let download = downloadSuffix(for: song)
        if !download.isEmpty { suffixes.append(download) }
        let effective = effectiveSuffix(for: song)
        if !effective.isEmpty && !suffixes.contains(effective) { suffixes.append(effective) }
        if let raw = song.suffix?.lowercased(), !raw.isEmpty && !suffixes.contains(raw) {
            suffixes.append(raw)
        }
        for fallback in ["mp3", "flac", "m4a", "opus", "ogg", "aac", "wav"] where !suffixes.contains(fallback) {
            suffixes.append(fallback)
        }
        return suffixes
    }

    static func minimumExpectedCacheBytes(for song: SubsonicSong) -> Int {
        minimumExpectedCacheBytes(duration: song.duration)
    }

    nonisolated static func minimumExpectedCacheBytes(duration: Int?) -> Int {
        if let duration, duration > 0 {
            return max(4096, Int(Double(duration) * 1500 * 0.75))
        }
        return 4096
    }

    func cachedURL(for song: SubsonicSong) -> URL? {
        guard let cache else { return nil }
        let minBytes = Self.minimumExpectedCacheBytes(for: song)
        for suffix in candidateSuffixes(for: song) {
            let key = CacheManager.streamKey(songId: song.id, suffix: suffix)
            let url = cache.fileURL(for: .streams, key: key)
            let exists = cachedStreamKeysSeeded
                ? cachedStreamKeys.contains(url.lastPathComponent)
                : FileManager.default.fileExists(atPath: url.path)
            guard exists else { continue }

            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size >= minBytes {
                return url
            } else {
                try? FileManager.default.removeItem(at: url)
                cachedStreamKeys.remove(url.lastPathComponent)
            }
        }
        return nil
    }

    func handleLocalCacheFailure(for song: SubsonicSong) {
        guard let cache else { return }
        for suffix in candidateSuffixes(for: song) {
            let key = CacheManager.streamKey(songId: song.id, suffix: suffix)
            let url = cache.fileURL(for: .streams, key: key)
            try? FileManager.default.removeItem(at: url)
            cachedStreamKeys.remove(url.lastPathComponent)
        }
        downloadedSongs.removeAll { $0.id == song.id }
        Task { await removeOfflineSong(song) }
        if !isOfflineSession, let stream = streamURL(for: song) {
            let recordURL = beginAutomaticPlaybackCache(for: song, streamURL: stream)
            play(url: stream, streamRecordURL: recordURL)
        } else {
            player.reportFailure("Unavailable".localized)
        }
    }

    func isCached(_ song: SubsonicSong) -> Bool {
        guard cache != nil else { return false }
        if !cachedStreamKeysSeeded { ensureCachedStreamKeysSeeded() }
        guard !cachedStreamKeys.isEmpty else { return false }
        if cachedStreamStems.contains(song.id) { return true }
        if Self.isLosslessStreamID(song.id) { return false }
        let primaryKey = CacheManager.streamKey(songId: song.id, suffix: downloadSuffix(for: song))
        if let name = cacheFileName(for: primaryKey), cachedStreamKeys.contains(name) {
            return true
        }
        for suffix in candidateSuffixes(for: song) {
            let key = CacheManager.streamKey(songId: song.id, suffix: suffix)
            if let name = cacheFileName(for: key), cachedStreamKeys.contains(name) {
                return true
            }
        }
        return false
    }

    func rebuildCachedStreamStems() {
        var stems: Set<String> = []
        stems.reserveCapacity(cachedStreamKeys.count)
        for key in cachedStreamKeys {
            if let dot = key.lastIndex(of: "."), dot != key.startIndex {
                stems.insert(String(key[..<dot]))
            } else {
                stems.insert(key)
            }
        }
        cachedStreamStems = stems
    }

    private static func isLosslessStreamID(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        var previousWasDot = false
        for scalar in id.unicodeScalars {
            let allowed = (scalar >= "0" && scalar <= "9")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || scalar == "-" || scalar == "_" || scalar == "."
            if !allowed { return false }
            if scalar == "." {
                if previousWasDot { return false }
                previousWasDot = true
            } else {
                previousWasDot = false
            }
        }
        return id.unicodeScalars.first != "." && id.unicodeScalars.last != "."
    }

    private func cacheFileName(for key: String) -> String? {
        guard let cache else { return nil }
        return cache.fileURL(for: .streams, key: key).lastPathComponent
    }
}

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
}
