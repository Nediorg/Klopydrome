import Foundation
import NavidromeClient

extension AppState {
    func setUpNextTrackPreloading() {
        player.onNextTrackPreloadRequest = { [weak self] song in
            guard let self, self.usesMPVEngine else { return nil }
            return self.cachedURL(for: song) ?? self.streamURL(for: song)
        }
    }
    var usesMPVEngine: Bool { serverConfig.effectivePlaybackEngine == .mpv }

    func effectiveSuffix(for song: SubsonicSong) -> String {
        if let format = serverConfig.format?.trimmingCharacters(in: .whitespacesAndNewlines), !format.isEmpty {
            if !usesMPVEngine && format.lowercased() == "opus" { return "mp3" }
            return format
        }
        if serverConfig.maxBitRate > 0 { return "mp3" }
        if !usesMPVEngine, PlaybackFormat.needsTranscode(song.suffix) { return "mp3" }
        let cleaned = song.suffix?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return cleaned.isEmpty ? "mp3" : cleaned
    }

    func streamURL(for song: SubsonicSong, estimateContentLength: Bool? = nil) -> URL? {
        guard let client else { return nil }
        let estimate = estimateContentLength ?? !usesMPVEngine
        if let format = serverConfig.format, !format.isEmpty {
            let matchesSource = usesMPVEngine
                && serverConfig.maxBitRate == 0
                && song.suffix?.lowercased() == format.lowercased()
            let requestedFormat: String? = (!usesMPVEngine && format.lowercased() == "opus")
                ? "mp3"
                : (matchesSource ? nil : format)
            return client.streamURL(
                songId: song.id,
                maxBitRate: serverConfig.maxBitRate,
                format: requestedFormat,
                estimateContentLength: estimate
            )
        }
        if !usesMPVEngine, PlaybackFormat.needsTranscode(song.suffix) {
            return client.streamURL(
                songId: song.id,
                maxBitRate: serverConfig.maxBitRate,
                format: "mp3",
                estimateContentLength: estimate
            )
        }
        return client.streamURL(
            songId: song.id,
            maxBitRate: serverConfig.maxBitRate,
            estimateContentLength: estimate
        )
    }

    func downloadSuffix(for song: SubsonicSong) -> String {
        if serverConfig.effectiveDownloadTranscoded {
            return effectiveSuffix(for: song)
        }
        let cleaned = song.suffix?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return cleaned.isEmpty ? "mp3" : cleaned
    }

    func downloadStreamURL(for song: SubsonicSong) -> URL? {
        guard let client else { return nil }
        if serverConfig.effectiveDownloadTranscoded {
            return streamURL(for: song, estimateContentLength: false)
        }
        return client.downloadURL(songId: song.id, maxBitRate: 0, format: "raw")
            ?? client.streamURL(songId: song.id, maxBitRate: 0, estimateContentLength: false)
    }

    func startLocalOrBuffered(_ song: SubsonicSong) -> Bool {
        setUpNextTrackPreloading()
        if let cached = cachedURL(for: song) {
            play(url: cached)
            return true
        }

        guard let url = streamURL(for: song) else { return false }
        if usesMPVEngine {
            let streamRecordURL = beginAutomaticPlaybackCache(for: song, streamURL: url)
            play(url: url, streamRecordURL: streamRecordURL)
        } else {
            play(url: url)
            scheduleBackgroundCacheIfNeeded(for: song)
        }
        return true
    }

    func play(url: URL, streamRecordURL: URL? = nil) {
        if usesMPVEngine {
            player.playMPV(url, streamRecordURL: streamRecordURL)
        } else {
            player.playURL(url)
        }
    }

    func configurePlayerLifecycle() {
        player.onDiscordPresenceUpdate = { [weak self] in
            self?.refreshDiscordRichPresence()
        }
        player.onArtworkLoaded = { coverArt, image in
            let controller = MiniPlayerPanelController.shared
            guard controller.isPanelActive else { return }
            MiniPlayerVariableBlurCache.shared.prewarmBlur(
                coverArt: coverArt,
                source: image,
                size: controller.userCompactSide
            )
        }
        DiscordRPCTransport.onStatusChange = { [weak self] status in
            Task { @MainActor in
                guard let self, self.discordConnectionStatus != status else { return }
                self.discordConnectionStatus = status
            }
        }
        player.onTrackRequest = { [weak self] song in
            self?.startCurrent(song)
        }
        player.onTrackPromoted = { [weak self] song in
            self?.handleTrackPromoted(song)
        }
        player.onStreamRecordFinished = { [weak self] completion in
            guard let self, let recording = self.consumeAutomaticPlaybackRecording(matching: completion.url) else {
                try? FileManager.default.removeItem(at: completion.url)
                return
            }
            Task { await self.finishAutomaticPlaybackCache(recording: recording, completion: completion) }
        }
        player.onLocalFilePlaybackFailed = { [weak self] song in
            self?.handleLocalCacheFailure(for: song)
        }
        player.onTrackEnded = { [weak self] in
            self?.handleTrackEnded()
        }
        player.onTrackCrossfaded = { [weak self] ended in
            self?.handleTrackCrossfaded(ended)
        }
    }

    private func handleTrackEnded() {
        discordSnoozeSongID = nil
        let skipScrobble = player.skipNextSubmissionScrobble
        player.skipNextSubmissionScrobble = false
        if !skipScrobble, scrobblingEnabled, allowsNetworkRequests, let ended = player.currentSong {
            let id = ended.id
            let capturedClient = client
            Task { try? await capturedClient?.scrobble(id: id, submission: true) }
        }
        player.trackDidFinish()
    }

    private func handleTrackCrossfaded(_ ended: SubsonicSong) {
        discordSnoozeSongID = nil
        if scrobblingEnabled, allowsNetworkRequests {
            let id = ended.id
            let capturedClient = client
            Task { try? await capturedClient?.scrobble(id: id, submission: true) }
        }
        if let promoted = player.currentSong {
            handleTrackPromoted(promoted)
        }
    }

    private enum QueueInsertPosition {
        case next
        case later
        case index(Int)
    }

    func isPlayable(_ song: SubsonicSong) -> Bool {
        !isOfflineSession || isCached(song)
    }

    func playableSongs(_ songs: [SubsonicSong]) -> [SubsonicSong] {
        isOfflineSession ? songs.filter { isCached($0) } : songs
    }

    var offlinePlayableAlbumIDs: Set<String> {
        var ids = Set(downloadedSongs.compactMap { $0.albumId ?? $0.parent })
        for (albumID, detail) in library.albumDetails where detail.song?.contains(where: { isCached($0) }) == true {
            ids.insert(albumID)
        }
        return ids
    }

    func playableAlbums(_ albums: [SubsonicAlbum]) -> [SubsonicAlbum] {
        guard isOfflineSession else { return albums }
        let validIDs = offlinePlayableAlbumIDs
        return albums.filter { validIDs.contains($0.id) }
    }

    func jumpToQueueIndex(_ index: Int) {
        guard player.queue.indices.contains(index) else { return }
        guard isPlayable(player.queue[index]) else { return }
        player.jump(to: index)
    }

    func playNext(_ song: SubsonicSong) { playNext([song]) }
    func playNext(_ songs: [SubsonicSong]) { enqueue(songs, at: .next, startIfEmpty: true) }
    func playLater(_ song: SubsonicSong) { playLater([song]) }
    func playLater(_ songs: [SubsonicSong]) { enqueue(songs, at: .later, startIfEmpty: true) }
    func clearQueue() { player.setQueue([]) }
    func removeFromQueue(at index: Int) { player.remove(at: index) }
    func removeFromQueue(at indices: IndexSet) { player.removeBatch(at: indices) }
    func insertIntoQueue(_ songs: [SubsonicSong], at index: Int) { enqueue(songs, at: .index(index), startIfEmpty: false) }

    private func enqueue(_ songs: [SubsonicSong], at position: QueueInsertPosition, startIfEmpty: Bool) {
        guard !songs.isEmpty else { return }
        let playable = playableSongs(songs)
        guard !playable.isEmpty else { return }
        if startIfEmpty && player.queue.isEmpty {
            play(playable, at: 0)
            return
        }
        let targetIndex: Int
        switch position {
        case .next:
            targetIndex = min(player.currentIndex + 1, player.queue.count)
        case .later:
            targetIndex = player.queue.count
        case .index(let index):
            targetIndex = index
        }
        player.insert(playable, at: targetIndex)
    }

    func moveInQueue(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        player.move(fromOffsets: offsets, toOffset: destination)
        saveQueueToServer()
    }

    func clearHistory() {
        player.clearHistory()
    }

    func play(
        _ songs: [SubsonicSong],
        at index: Int = 0,
        context: PlaybackContext? = nil
    ) {
        pendingPlayRequestTask?.cancel()
        pendingPlayRequestTask = nil
        guard !songs.isEmpty else { return }
        let playable = playableSongs(songs)
        guard !playable.isEmpty else { return }
        let playIndex: Int
        if isOfflineSession {
            let targetSong = songs.indices.contains(index) ? songs[index] : nil
            if let targetSong, let matchedIndex = playable.firstIndex(where: { $0.id == targetSong.id }) {
                playIndex = matchedIndex
            } else {
                playIndex = 0
            }
        } else {
            playIndex = min(max(0, index), playable.count - 1)
        }
        player.setQueue(playable, startAt: playIndex, context: context)
    }

    func play(
        _ song: SubsonicSong,
        in queue: [SubsonicSong] = [],
        context: PlaybackContext? = nil
    ) {
        if queue.isEmpty {
            play([song], at: 0, context: context)
            return
        }
        let index = queue.firstIndex(where: { $0.id == song.id }) ?? 0
        play(queue, at: index, context: context)
    }

    func playShuffled(
        _ songs: [SubsonicSong],
        context: PlaybackContext? = nil
    ) {
        pendingPlayRequestTask?.cancel()
        pendingPlayRequestTask = nil
        guard !songs.isEmpty else { return }
        let playable = playableSongs(songs)
        guard !playable.isEmpty else { return }
        player.shufflePreferenceEnabled = true
        let startIndex = Int.random(in: 0..<playable.count)
        player.setQueue(playable, startAt: startIndex, context: context)
    }

    func albumSongs(_ album: SubsonicAlbum) async -> [SubsonicSong] {
        if !isOfflineSession, let client {
            if let serverSongs = (try? await client.getAlbum(id: album.id))?.song, !serverSongs.isEmpty {
                return serverSongs
            }
        }
        let localTracks = downloadedSongs.filter { ($0.albumId ?? $0.parent) == album.id }
        return localTracks.sorted {
            let disc0 = $0.discNumber ?? 1
            let disc1 = $1.discNumber ?? 1
            if disc0 != disc1 { return disc0 < disc1 }
            return ($0.track ?? 0) < ($1.track ?? 0)
        }
    }

    func play(_ album: SubsonicAlbum) {
        pendingPlayRequestTask?.cancel()
        let epoch = activeSessionEpoch
        pendingPlayRequestTask = Task { [weak self] in
            guard let self else { return }
            let songs = await self.albumSongs(album)
            guard !Task.isCancelled, self.activeSessionEpoch == epoch, !songs.isEmpty else { return }
            self.play(songs, at: 0, context: .album(album))
        }
    }

    func playShuffled(_ album: SubsonicAlbum) async {
        let epoch = activeSessionEpoch
        let songs = await albumSongs(album)
        guard activeSessionEpoch == epoch, !songs.isEmpty else { return }
        playShuffled(songs, context: .album(album))
    }

    func playNext(_ album: SubsonicAlbum) async {
        let epoch = activeSessionEpoch
        let songs = await albumSongs(album)
        guard activeSessionEpoch == epoch, !songs.isEmpty else { return }
        playNext(songs)
    }

    func playLater(_ album: SubsonicAlbum) async {
        let epoch = activeSessionEpoch
        let songs = await albumSongs(album)
        guard activeSessionEpoch == epoch, !songs.isEmpty else { return }
        playLater(songs)
    }

    func playStation(from song: SubsonicSong) {
        pendingPlayRequestTask?.cancel()
        pendingPlayRequestTask = nil
        guard allowsNetworkRequests, let client else {
            play([song])
            return
        }
        let epoch = activeSessionEpoch
        pendingPlayRequestTask = Task { [weak self] in
            var similar = (try? await client.getSimilarSongs2(id: song.id, count: 50)) ?? []
            if similar.isEmpty, let artistId = song.artistId, !artistId.isEmpty {
                similar = (try? await client.getTopSongs(artist: song.artist, artistId: artistId, count: 50)) ?? []
            }
            if similar.isEmpty, let albumId = song.albumId {
                similar = (try? await client.getAlbum(id: albumId))?.song ?? []
            }
            guard !Task.isCancelled, let self, self.activeSessionEpoch == epoch else { return }
            var stationQueue = [song]
            stationQueue.append(contentsOf: similar.filter { $0.id != song.id })
            self.play(stationQueue, at: 0)
        }
    }

    func saveQueueToServer() {
        guard queuePersistenceEnabled, let client,
              !player.queue.isEmpty else { return }
        let ids = player.queue.map(\.id)
        let currentId = player.currentSong?.id
        let position = player.currentTime * 1000.0
        queueSaveTask?.cancel()
        queueSaveTask = Task {
            guard !Task.isCancelled else { return }
            try? await client.savePlayQueue(
                songIds: ids,
                currentId: currentId,
                position: position
            )
        }
    }

    func restoreQueueFromServer() async {
        guard queuePersistenceEnabled, let client else { return }
        let epoch = activeSessionEpoch
        queueRestoreTask?.cancel()
        let task = Task { [weak self] in
            guard let queue = try? await client.getPlayQueue(),
                  !Task.isCancelled,
                  let entries = queue.entry, !entries.isEmpty else { return }
            let targetIndex: Int
            if let current = queue.current, let index = entries.firstIndex(where: { $0.id == current }) {
                targetIndex = index
            } else {
                targetIndex = 0
            }
            await MainActor.run {
                guard let self, self.activeSessionEpoch == epoch, !Task.isCancelled else { return }
                self.applyRestoredPlayQueue(entries: entries, targetIndex: targetIndex, positionMs: queue.position)
            }
        }
        queueRestoreTask = task
        await task.value
    }

    @MainActor
    func applyRestoredPlayQueue(entries: [SubsonicSong], targetIndex: Int, positionMs: Int?) {
        guard entries.indices.contains(targetIndex) else { return }
        let isActivePlayback = player.hasLoadedItem || player.isLoading || player.isPlaying
        if isActivePlayback, let previousID = player.currentSong?.id {
            if previousID == entries[targetIndex].id {
                player.shuffle = false
                player.shuffleState.originalQueue = []
                player.queue = entries
                player.currentIndex = targetIndex
                player.syncPreloadedNextWithQueue()
            }
            return
        }
        player.shuffle = false
        player.shuffleState.originalQueue = []
        player.queue = entries
        player.currentIndex = targetIndex
        player.startCurrent(autoPlay: false, recordHistory: false)
        if let positionMs, positionMs > 0 {
            player.seek(to: Double(positionMs) / 1000.0)
        }
        player.pause()
        saveQueueToServer()
    }

    private func prepareActiveTrackSession(for song: SubsonicSong) {
        if discordSnoozeSongID != song.id {
            discordSnoozeSongID = nil
        }
        currentCacheTask?.cancel()
        lyricsTask?.cancel()
        scrobbleTask?.cancel()

        lyricsTask = Task { await lyrics.load(song: song, client: client, cache: cache) }

        if let client {
            saveQueueToServer()
            if scrobblingEnabled, allowsNetworkRequests, player.isPlaying {
                scrobbleTask = Task { try? await client.scrobble(id: song.id, submission: false) }
            }
        }
        setUpNextTrackPreloading()
        refreshDiscordRichPresence()
    }

    private func notifyTrackChangeIfNeeded(for song: SubsonicSong) {
        guard serverConfig.effectiveTrackNotificationsEnabled, player.isPlaying else { return }
        TrackNotificationCenter.shared.notifyTrackChange(song: song) { [weak self] in
            await self?.notificationCoverData(for: song)
        }
    }

    private func notificationCoverData(for song: SubsonicSong) async -> Data? {
        if let existing = coverArtData(for: song) { return existing }
        guard let coverArt = song.coverArt, !coverArt.isEmpty else { return nil }
        _ = await CoverArtStore.shared.image(coverArt: coverArt, size: 240)
        return coverArtData(for: song)
    }

    func scheduleBackgroundCacheIfNeeded(for song: SubsonicSong) {
        guard serverConfig.cacheEnabled, !isCached(song), cachedURL(for: song) == nil else { return }
        currentCacheTask?.cancel()
        activeCacheTasks.insert(song.id)
        updateCachingFlag()
        currentCacheTask = Task { await cacheCurrentInBackground(song) }
    }

    func startCurrent(_ song: SubsonicSong) {
        prepareActiveTrackSession(for: song)
        if startLocalOrBuffered(song) {
            notifyTrackChangeIfNeeded(for: song)
            return
        }
        player.reportFailure("This track is not downloaded for offline listening.".localized)
    }

    func handleTrackPromoted(_ song: SubsonicSong) {
        prepareActiveTrackSession(for: song)
        notifyTrackChangeIfNeeded(for: song)
        scheduleBackgroundCacheIfNeeded(for: song)
    }

    private func cacheCurrentInBackground(_ song: SubsonicSong) async {
        defer {
            activeCacheTasks.remove(song.id)
            updateCachingFlag()
        }
        try? await downloadToCache(song, isExplicitDownload: false)
    }

    private func updateCachingFlag() {
        player.isCaching = activeCacheTasks.contains(player.currentSong?.id ?? "")
    }
}
