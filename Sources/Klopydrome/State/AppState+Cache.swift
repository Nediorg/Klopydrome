import Foundation
import NavidromeClient

extension AppState {
    nonisolated static func candidateStreamSuffixes(
        preferred: [String?] = [],
        songSuffix: String?
    ) -> [String] {
        var suffixes: [String] = []
        for raw in preferred + [songSuffix] + ["mp3", "flac", "m4a", "opus", "ogg", "aac", "wav"] {
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if !trimmed.isEmpty && !suffixes.contains(trimmed) {
                suffixes.append(trimmed)
            }
        }
        return suffixes
    }

    func candidateSuffixes(for song: SubsonicSong) -> [String] {
        Self.candidateStreamSuffixes(
            preferred: [downloadSuffix(for: song), effectiveSuffix(for: song)],
            songSuffix: song.suffix
        )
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
                cachedStreamKeys.remove(url.lastPathComponent)
                Task { await cache.removeFile(for: .streams, key: key) }
            }
        }
        return nil
    }

    func handleLocalCacheFailure(for song: SubsonicSong) {
        guard let cache else { return }
        let keysToRemove = candidateSuffixes(for: song).map {
            CacheManager.streamKey(songId: song.id, suffix: $0)
        }
        for key in keysToRemove {
            let url = cache.fileURL(for: .streams, key: key)
            cachedStreamKeys.remove(url.lastPathComponent)
        }
        downloadedSongs.removeAll { $0.id == song.id }
        Task {
            for key in keysToRemove {
                await cache.removeFile(for: .streams, key: key)
            }
            await removeOfflineSong(song)
            await syncProtectedCacheKeys()
        }
        if !isOfflineSession, let stream = streamURL(for: song) {
            let recordURL = beginAutomaticPlaybackCache(for: song, streamURL: stream)
            play(url: stream, streamRecordURL: recordURL)
        } else {
            player.reportFailure("Unavailable".localized)
        }
    }

    func isCached(_ song: SubsonicSong) -> Bool {
        guard let cache else { return false }
        if !cachedStreamKeysSeeded {
            ensureCachedStreamKeysSeeded()
            if cachedStreamKeys.isEmpty {
                return hasUnseededCachedFile(for: song, in: cache)
            }
        }
        guard !cachedStreamKeys.isEmpty else { return false }
        if cachedStreamStems.contains(song.id) { return true }
        if CacheManager.isSafeRawKey(song.id),
           hasOnlySafeDotFreeSuffixes(for: song) {
            return false
        }
        return matchesAnyCachedStreamKey(for: song)
    }

    private func hasUnseededCachedFile(for song: SubsonicSong, in cache: CacheManager) -> Bool {
        candidateSuffixes(for: song).contains { suffix in
            let key = CacheManager.streamKey(songId: song.id, suffix: suffix)
            return FileManager.default.fileExists(atPath: cache.fileURL(for: .streams, key: key).path)
        }
    }

    private func matchesAnyCachedStreamKey(for song: SubsonicSong) -> Bool {
        let primaryKey = CacheManager.streamKey(songId: song.id, suffix: downloadSuffix(for: song))
        if let name = cacheFileName(for: primaryKey), cachedStreamKeys.contains(name) {
            return true
        }
        return candidateSuffixes(for: song).contains { suffix in
            let key = CacheManager.streamKey(songId: song.id, suffix: suffix)
            guard let name = cacheFileName(for: key) else { return false }
            return cachedStreamKeys.contains(name)
        }
    }

    private func hasOnlySafeDotFreeSuffixes(for song: SubsonicSong) -> Bool {
        let suffixes = [downloadSuffix(for: song), effectiveSuffix(for: song), song.suffix]
        return suffixes.compactMap { $0 }.allSatisfy { suffix in
            !suffix.contains(".") && CacheManager.isSafeRawKey(suffix)
        }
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

    private func cacheFileName(for key: String) -> String? {
        guard let cache else { return nil }
        return cache.fileURL(for: .streams, key: key).lastPathComponent
    }

    var stagingDirectory: URL? {
        guard let cache else { return nil }
        let dir = cache.directory(for: .streams)
            .deletingLastPathComponent()
            .appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func beginAutomaticPlaybackCache(for song: SubsonicSong, streamURL: URL? = nil) -> URL? {
        cancelAutomaticPlaybackCache()
        guard serverConfig.cacheEnabled, usesMPVEngine, !isCached(song),
              cache != nil else { return nil }
        if let streamURL,
           URLComponents(url: streamURL, resolvingAgainstBaseURL: false)?
               .queryItems?.contains(where: { $0.name == "timeOffset" }) == true {
            return nil
        }

        guard let directory = stagingDirectory else { return nil }
        let temporaryURL = directory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(effectiveSuffix(for: song))
        automaticPlaybackRecording = (song, temporaryURL)
        return temporaryURL
    }

    func cancelAutomaticPlaybackCache() {
        player.cancelStreamRecord()
        automaticPlaybackRecording = nil
    }

    func consumeAutomaticPlaybackRecording(matching url: URL) -> (song: SubsonicSong, temporaryURL: URL)? {
        guard let recording = automaticPlaybackRecording,
              recording.temporaryURL == url else {
            return nil
        }
        automaticPlaybackRecording = nil
        return recording
    }

    func finishAutomaticPlaybackCache(_ completion: MPVPlaybackEngine.StreamRecordCompletion) async {
        guard let recording = consumeAutomaticPlaybackRecording(matching: completion.url) else {
            try? FileManager.default.removeItem(at: completion.url)
            return
        }
        await finishAutomaticPlaybackCache(recording: recording, completion: completion)
    }

    func finishAutomaticPlaybackCache(
        recording: (song: SubsonicSong, temporaryURL: URL),
        completion: MPVPlaybackEngine.StreamRecordCompletion
    ) async {
        let temporaryURL = completion.url
        let epoch = activeSessionEpoch
        guard let cache else {
            try? FileManager.default.removeItem(at: temporaryURL)
            return
        }
        let metaDuration = Double(recording.song.duration ?? 0)
        let expectedDuration = max(metaDuration, completion.streamDuration)
        if expectedDuration > 0 {
            let tolerance = player.silenceTrimMode == .off
                ? max(4.0, expectedDuration * 0.05)
                : max(12.0, expectedDuration * 0.15)
            guard completion.reachedTime + tolerance >= expectedDuration else {
                try? FileManager.default.removeItem(at: temporaryURL)
                return
            }
        }
        let minBytes = AppState.minimumExpectedCacheBytes(for: recording.song)
        let isValid = await Task.detached(priority: .utility) {
            guard let fileSize = (try? temporaryURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                  fileSize >= minBytes,
                  AudioFileValidator.isValidAudioFile(at: temporaryURL) else {
                try? FileManager.default.removeItem(at: temporaryURL)
                return false
            }
            return true
        }.value
        guard isValid else { return }
        guard activeSessionEpoch == epoch, self.cache === cache else {
            try? FileManager.default.removeItem(at: temporaryURL)
            return
        }

        let recordedSuffix = temporaryURL.pathExtension
        let key = CacheManager.streamKey(
            songId: recording.song.id,
            suffix: recordedSuffix.isEmpty ? effectiveSuffix(for: recording.song) : recordedSuffix
        )
        let meta = AudioTagMetadata(song: recording.song, coverArtData: coverArtData(for: recording.song))
        try? await AudioMetadataWriter.inject(meta, into: temporaryURL)
        guard activeSessionEpoch == epoch, self.cache === cache else {
            try? FileManager.default.removeItem(at: temporaryURL)
            return
        }
        do {
            try await cache.moveFile(from: temporaryURL, to: .streams, key: key)
            guard activeSessionEpoch == epoch, self.cache === cache else { return }
            cachedStreamKeys.insert(cache.fileURL(for: .streams, key: key).lastPathComponent)
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
    }

    func applyCacheLimits() async {
        guard let cache else { return }
        var limits = CacheLimits.default
        let total = serverConfig.totalCacheLimitBytes ?? CacheLimits.default.maxTotalBytes
        var stream = serverConfig.streamCacheLimitBytes ?? CacheLimits.default.maxStreamsBytes
        if stream > total { stream = total }
        limits.maxStreamsBytes = stream
        limits.maxTotalBytes = total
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

        let (validKeys, invalidKeys) = await Task.detached(priority: .utility) {
            var valid: [String] = []
            var invalid: [String] = []
            valid.reserveCapacity(keys.count)
            for key in keys {
                let url = streamsDir.appendingPathComponent(key)
                if AudioFileValidator.isValidAudioFile(at: url) {
                    valid.append(key)
                } else {
                    invalid.append(key)
                }
            }
            Self.pruneStaleRecordings(
                streamsDirectory: streamsDir,
                activeURL: activeURL,
                olderThan: staleCutoff
            )
            return (valid, invalid)
        }.value

        guard !Task.isCancelled, activeSessionEpoch == epoch, self.cache === cache else { return }
        for key in invalidKeys {
            await cache.removeFile(for: .streams, key: key)
        }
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

    func attachCacheEvictionHook(to cache: CacheManager) {
        Task {
            await cache.setOnStreamsEvicted { [weak self, weak cache] evictedKeys in
                Task { @MainActor [weak self, weak cache] in
                    guard let self, let cache, self.cache === cache else { return }
                    self.cachedStreamKeys.subtract(evictedKeys)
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
        MiniPlayerVariableBlurCache.shared.clear()
        clearInMemoryCaches()
        guard let cache else { return }
        await cache.clear()
    }

    func clearAudioPlaybackCache() async {
        cancelAutomaticPlaybackCache()
        guard let cache else { return }
        if downloadedSongs.isEmpty, offlineRepository != nil {
            await restoreOfflineCatalog()
        }
        await syncProtectedCacheKeys()
        await cache.clear(kind: .streams, preservingProtected: true)
        let remaining = await cache.fileKeys(for: .streams)
        cachedStreamKeys = Set(remaining)
        cachedStreamKeysSeeded = true
    }

    func clearCoverCache() async {
        CoverArtStore.shared.clearMemoryCache()
        MiniPlayerVariableBlurCache.shared.clear()
        guard let cache else { return }
        await cache.clear(kind: .covers)
    }
}
