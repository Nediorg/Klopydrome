import AppKit
import Foundation
import NavidromeClient
import os

extension AppState {
    func downloadTrack(_ song: SubsonicSong) {
        let localURL = cachedURL(for: song)
        let canDownloadRemotely = allowsNetworkRequests && client != nil
        guard canDownloadRemotely || localURL != nil else { return }
        let panel = TrackDownload.savePanel(for: song)
        let originalFilename = panel.nameFieldStringValue
        let transcodeSettings = canDownloadRemotely ? TrackDownload.transcodeSettings(in: serverConfig) : nil
        let accessory = TrackDownload.originalFormatAccessory(transcodeAvailable: transcodeSettings != nil)
        let toggleTarget = SavePanelFormatToggleTarget(
            panel: panel,
            originalFilename: originalFilename,
            transcodeFormat: transcodeSettings?.format
        )
        accessory.checkbox.target = toggleTarget
        accessory.checkbox.action = #selector(SavePanelFormatToggleTarget.handleToggle(_:))
        panel.accessoryView = accessory.container

        let modalResponse = withExtendedLifetime(toggleTarget) {
            panel.runModal()
        }
        guard modalResponse == .OK, let chosenURL = panel.url else { return }

        if let localURL, !canDownloadRemotely {
            exportCachedOfflineTrack(from: localURL, to: chosenURL, song: song)
            return
        }

        guard let client else { return }
        let wantsOriginal = accessory.checkbox.state == .on || transcodeSettings == nil
        let remoteURL: URL?
        let destinationURL = chosenURL
        var exportMetadata: AudioTagMetadata?
        if wantsOriginal {
            remoteURL = client.downloadURL(songId: song.id, maxBitRate: 0, format: "raw")
        } else if let transcodeSettings {
            exportMetadata = AudioTagMetadata(song: song, coverArtData: coverArtData(for: song))
            remoteURL = client.streamURL(songId: song.id,
                                         maxBitRate: transcodeSettings.maxBitRate,
                                         format: transcodeSettings.format,
                                         estimateContentLength: false)
        } else {
            remoteURL = nil
        }
        guard let remoteURL else { return }

        let cookieHeader = client.cookieHeader(for: remoteURL)
        Task {
            await TrackDownload.transfer(
                remoteURL,
                to: destinationURL,
                cookieHeader: cookieHeader,
                metadata: exportMetadata
            )
        }
    }

    private func exportCachedOfflineTrack(from localURL: URL, to chosenURL: URL, song: SubsonicSong) {
        let meta = AudioTagMetadata(song: song, coverArtData: coverArtData(for: song))
        Task.detached(priority: .userInitiated) {
            let staged = chosenURL.deletingLastPathComponent()
                .appendingPathComponent(".\(UUID().uuidString).\(chosenURL.pathExtension)")
            defer { try? FileManager.default.removeItem(at: staged) }
            guard (try? FileManager.default.copyItem(at: localURL, to: staged)) != nil else { return }
            try? await AudioMetadataWriter.inject(meta, into: staged)
            if FileManager.default.fileExists(atPath: chosenURL.path) {
                _ = try? FileManager.default.replaceItemAt(chosenURL, withItemAt: staged)
            } else {
                try? FileManager.default.moveItem(at: staged, to: chosenURL)
            }
        }
    }

    func removeFromCache(_ song: SubsonicSong) async {
        guard let cache else { return }
        for suffix in candidateSuffixes(for: song) {
            let key = CacheManager.streamKey(songId: song.id, suffix: suffix)
            let fileName = cache.fileURL(for: .streams, key: key).lastPathComponent
            if cachedStreamKeys.contains(fileName) || !cachedStreamKeysSeeded {
                await cache.removeFile(for: .streams, key: key)
                cachedStreamKeys.remove(fileName)
            }
        }
        downloadedSongs.removeAll { $0.id == song.id }
        await removeOfflineSong(song)
        await syncProtectedCacheKeys()
    }

    func cancelDownload(_ song: SubsonicSong) {
        cancelledDownloads.insert(song.id)
        if let tokens = downloadCancellationTokens[song.id] {
            for token in tokens.values {
                token.withLock { $0 = true }
            }
        }
    }

    func downloadToCache(_ song: SubsonicSong, isExplicitDownload: Bool = true) async throws {
        guard let cache, let url = downloadStreamURL(for: song) else {
            if isExplicitDownload { downloadProgress.removeValue(forKey: song.id) }
            throw SubsonicError.invalidURL
        }
        let (tokenID, token) = registerDownloadCancellationToken(for: song.id)
        defer { unregisterDownloadCancellationToken(for: song.id, tokenID: tokenID) }
        let epoch = activeSessionEpoch
        let key = CacheManager.streamKey(songId: song.id, suffix: downloadSuffix(for: song))
        let stagingDir = stagingDirectory ?? FileManager.default.temporaryDirectory
        let temp = stagingDir.appendingPathComponent(UUID().uuidString).appendingPathExtension(downloadSuffix(for: song))
        do {
            if isExplicitDownload || downloadProgress[song.id] == nil { downloadProgress[song.id] = 0.0 }
            try await TrackDownload.streamToFile(
                url: url,
                destination: temp,
                cookieHeader: client?.cookieHeader(for: url),
                minimumExpectedBytes: Int64(Self.minimumExpectedCacheBytes(for: song)),
                validateAudioFile: true,
                isCancelled: { @Sendable in token.withLock { $0 } },
                onProgress: { @Sendable [weak self] progress in
                    Task { @MainActor in
                        guard self?.activeSessionEpoch == epoch else { return }
                        if isExplicitDownload || self?.downloadProgress[song.id] != nil {
                            self?.downloadProgress[song.id] = progress
                        }
                    }
                }
            )
            let meta = AudioTagMetadata(song: song, coverArtData: coverArtData(for: song))
            try? await AudioMetadataWriter.inject(meta, into: temp)
            try await finalizeCachedDownload(
                song: song, staged: (temp, key, cache), isExplicitDownload: isExplicitDownload, epoch: epoch
            )
        } catch {
            await handleCachedDownloadFailure(
                songID: song.id, tempURL: temp, isExplicitDownload: isExplicitDownload, epoch: epoch
            )
            throw error
        }
    }

    private func registerDownloadCancellationToken(for songID: String) -> (UUID, OSAllocatedUnfairLock<Bool>) {
        let tokenID = UUID()
        let token = OSAllocatedUnfairLock<Bool>(initialState: cancelledDownloads.contains(songID))
        downloadCancellationTokens[songID, default: [:]][tokenID] = token
        return (tokenID, token)
    }

    private func unregisterDownloadCancellationToken(for songID: String, tokenID: UUID) {
        downloadCancellationTokens[songID]?.removeValue(forKey: tokenID)
        if downloadCancellationTokens[songID]?.isEmpty == true {
            downloadCancellationTokens.removeValue(forKey: songID)
        }
    }

    private func handleCachedDownloadFailure(
        songID: String,
        tempURL: URL,
        isExplicitDownload: Bool,
        epoch: UUID
    ) async {
        if activeSessionEpoch == epoch {
            let hasOtherTransfer = (downloadCancellationTokens[songID]?.count ?? 0) > 1
            if isExplicitDownload || !hasOtherTransfer {
                downloadProgress.removeValue(forKey: songID)
                cancelledDownloads.remove(songID)
            }
            if isExplicitDownload { await syncProtectedCacheKeys() }
        }
        try? FileManager.default.removeItem(at: tempURL)
    }

    private func finalizeCachedDownload(
        song: SubsonicSong,
        staged: (tempURL: URL, key: String, cache: CacheManager),
        isExplicitDownload: Bool,
        epoch: UUID
    ) async throws {
        guard activeSessionEpoch == epoch, self.cache === staged.cache else { throw CancellationError() }
        if isExplicitDownload { await protectStreamKeys(for: song, in: staged.cache) }
        try await staged.cache.moveFile(from: staged.tempURL, to: .streams, key: staged.key)
        guard activeSessionEpoch == epoch, self.cache === staged.cache else { return }
        downloadProgress.removeValue(forKey: song.id)
        cancelledDownloads.remove(song.id)
        cachedStreamKeys.insert(staged.cache.fileURL(for: .streams, key: staged.key).lastPathComponent)
        if isExplicitDownload {
            await persistOfflineSong(song)
            prependDownloaded(song)
        }
        fetchAndCacheLyricsIfMissing(for: song)
    }

    private func protectStreamKeys(for song: SubsonicSong, in cache: CacheManager) async {
        let keys = Set(candidateSuffixes(for: song).map { CacheManager.streamKey(songId: song.id, suffix: $0) })
        await cache.addProtectedKeys(keys)
    }

    private func fetchAndCacheLyricsIfMissing(for song: SubsonicSong) {
        guard let client else { return }
        Task { [weak self] in
            guard let cache = self?.cache else { return }
            let lyricsKey = LyricsStore.cacheKey(for: song.id)
            if await !cache.hasFile(for: .metadata, key: lyricsKey),
               let lyricsResult = await LyricsStore.fetchLyricsFromServer(song: song, client: client) {
                let payload = LyricsStore.CachedLyrics(
                    syncedLines: lyricsResult.syncedLines,
                    wordsByLine: lyricsResult.wordsByLine,
                    plainText: lyricsResult.plainText
                )
                if let data = try? JSONEncoder().encode(payload) {
                    _ = try? await cache.write(data: data, to: .metadata, key: lyricsKey)
                }
            }
        }
    }

    func register(downloading song: SubsonicSong) {
        if downloadingSongIDs.insert(song.id).inserted {
            downloadingSongs.append(song)
        }
        if downloadProgress[song.id] == nil {
            downloadProgress[song.id] = 0.0
        }
    }

    func unregisterDownload(from songs: [SubsonicSong]) {
        guard !songs.isEmpty else { return }
        let remainingTaskSongIDs = Set(activeDownloadTasks.flatMap { $0.songs.map(\.id) })
        let idsToRemove = Set(songs.map(\.id)).subtracting(remainingTaskSongIDs)
        guard !idsToRemove.isEmpty else { return }
        downloadingSongIDs.subtract(idsToRemove)
        downloadingSongs.removeAll { idsToRemove.contains($0.id) }
        for id in idsToRemove {
            downloadProgress.removeValue(forKey: id)
        }
    }

    func replaceDownloadedSongs(_ songs: [SubsonicSong]) {
        downloadedSongs = songs
    }

    func prependDownloaded(_ song: SubsonicSong) {
        if downloadedSongs.contains(where: { $0.id == song.id }) { return }
        downloadedSongs.insert(song, at: 0)
    }

    func coverArtData(for song: SubsonicSong) -> Data? {
        guard let coverArt = song.coverArt, let cache else { return nil }
        for size in CoverResolution.diskFallbackSizes {
            let key = CacheManager.coverKey(coverArt: coverArt, size: size)
            let fileURL = cache.fileURL(for: .covers, key: key)
            if let data = try? Data(contentsOf: fileURL), !data.isEmpty {
                return data
            }
        }
        return nil
    }
}

private final class SavePanelFormatToggleTarget: NSObject {
    weak var panel: NSSavePanel?
    let originalFilename: String
    let transcodeFormat: String?

    init(panel: NSSavePanel, originalFilename: String, transcodeFormat: String?) {
        self.panel = panel
        self.originalFilename = originalFilename
        self.transcodeFormat = transcodeFormat
    }

    @objc func handleToggle(_ sender: NSButton) {
        guard let panel else { return }
        let currentName = panel.nameFieldStringValue.isEmpty ? originalFilename : panel.nameFieldStringValue
        if sender.state == .on {
            let origExt = URL(fileURLWithPath: originalFilename).pathExtension
            if let restored = TrackDownload.filename(currentName, applyingFormat: origExt) {
                panel.nameFieldStringValue = restored
            }
        } else if let renamed = TrackDownload.filename(currentName, applyingFormat: transcodeFormat) {
            panel.nameFieldStringValue = renamed
        }
    }
}
