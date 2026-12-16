import Foundation
import AppKit
import NavidromeClient
import AVFoundation
import MediaPlayer
import Observation

enum PlaybackFormat {
    static let nativelyPlayable: Set<String> = [
        "mp3", "mp2", "m4a", "mp4", "m4b", "m4p", "aac", "alac",
        "flac", "wav", "wave", "aif", "aiff", "aifc", "caf", "amr",
        "mov", "m4v", "3gp", "3g2",
    ]

    static let lossless: Set<String> = [
        "flac", "alac", "wav", "wave", "aiff", "aif", "aifc", "ape", "wv", "dsf", "dff",
    ]

    static func needsTranscode(_ suffix: String?) -> Bool {
        guard let suffix = suffix?.lowercased(), !suffix.isEmpty else { return false }
        return !nativelyPlayable.contains(suffix)
    }

    static func isLossless(_ suffix: String?) -> Bool {
        guard let suffix = suffix?.lowercased() else { return false }
        return lossless.contains(suffix)
    }
}

@MainActor
@Observable
final class Player {
    enum RepeatMode: Equatable {
        case off
        case all
        case one
    }

    var queue: [SubsonicSong] = []
    var currentIndex = 0
    var isPlaying = false
    var isCrossfading = false
    @ObservationIgnored var crossfadeStepProgress: Double = 0
    @ObservationIgnored var lastMPVTimePosTimestamp: CFAbsoluteTime = 0
    @ObservationIgnored var lastCrossfadeCompletedNaturally = false
    @ObservationIgnored var remoteStreamRetryCount = 0
    @ObservationIgnored var remoteStreamRecoveryAnchorTime: Double?
    @ObservationIgnored var remoteStreamRecoveryTask: Task<Void, Never>?
    @ObservationIgnored var bufferingWatchdogTask: Task<Void, Never>?
    var nextTrackPreloadingEnabled = true
    var isLoading = false
    var isBuffering = false
    var isCaching = false
    var currentTime: Double = 0
    var duration: Double = 0
    var volume: Float = 1.0 {
        didSet {
            avPlayer?.volume = outputGain
            applyMPVVolumes()
        }
    }
    var outputGain: Float { PlaybackVolume.outputGain(for: volume) }
    var lastError: String?

    var shuffle = false
    @ObservationIgnored var shufflePreferenceEnabled = false
    var repeatMode: RepeatMode = .off

    var history: [SubsonicSong] = []

    var playbackContext: PlaybackContext?

    var currentPlaylist: PlaylistSummary? {
        if case .playlist(let summary) = playbackContext { return summary }
        return nil
    }

    var queueContextSubtitle: String? {
        guard !queue.isEmpty else { return nil }
        switch playbackContext {
        case .album(let album):
            return String(format: "From %@".localized, album.displayName)
        case .playlist(let summary):
            return String(format: "From %@".localized, summary.displayName)
        case .smartPlaylist(let smart):
            return String(format: "From %@".localized, smart.name)
        case nil:
            return nil
        }
    }

    @ObservationIgnored var onTrackRequest: ((SubsonicSong) -> Void)?
    @ObservationIgnored var onTrackPromoted: ((SubsonicSong) -> Void)?
    @ObservationIgnored var onDiscordPresenceUpdate: (() -> Void)?
    @ObservationIgnored var onArtworkLoaded: ((String, NSImage) -> Void)?
    @ObservationIgnored var onTrackEnded: (() -> Void)?
    @ObservationIgnored var onTrackCrossfaded: ((SubsonicSong) -> Void)?
    @ObservationIgnored var onNextTrackPreloadRequest: ((SubsonicSong) -> URL?)?
    @ObservationIgnored var onStreamRecordFinished: ((MPVPlaybackEngine.StreamRecordCompletion) -> Void)?
    @ObservationIgnored var onLocalFilePlaybackFailed: ((SubsonicSong) -> Void)?
    @ObservationIgnored var cookieHeaderProvider: ((URL) -> String?)?
    @ObservationIgnored var onRemoteStreamError: ((URL) -> Void)?

    @ObservationIgnored nonisolated(unsafe) var avPlayer: AVPlayer?
    enum EngineKind { case avPlayer, mpv }
    var engineKind: EngineKind = .mpv
    var mpvFallbackError: String?
    @ObservationIgnored var mpvEngine = MPVPlaybackEngine()
    @ObservationIgnored var currentSourceURL: URL?
    @ObservationIgnored var preloadedSourceURL: URL?
    @ObservationIgnored var preloadedNextSong: SubsonicSong?
    @ObservationIgnored var preloadedNextSongID: String?
    var crossfadeEnabled = false
    var crossfadeDuration: Double = CrossfadeMath.defaultDuration
    var crossfadeApplyToAlbums = false
    @ObservationIgnored var crossfadeEngine: MPVPlaybackEngine?
    @ObservationIgnored var crossfadeNextSongID: String?
    @ObservationIgnored var crossfadeSourceURL: URL?
    @ObservationIgnored var crossfadeFailedSongID: String?
    var activeCrossfade: ActiveCrossfade?
    @ObservationIgnored var crossfadeTimer: Timer?
    @ObservationIgnored var crossfadePreloadTask: Task<Void, Never>?
    @ObservationIgnored var crossfadePreloadGeneration = 0
    @ObservationIgnored var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored var skipNextSubmissionScrobble = false
    var replayGainMode: ReplayGainMode = .off
    var replayGainPreampDB: Float = PlaybackLoudness.defaultPreampDB
    var silenceTrimMode: SilenceTrimMode = .off
    var audioOutputDeviceUID: String?
    var audioExclusiveMode = false
    var mediaKeysEnabled = true
    let shuffleState = ShuffleState()
    @ObservationIgnored var timeObserverToken: Any?
    @ObservationIgnored var endObserver: NSObjectProtocol?
    @ObservationIgnored var statusObserver: NSKeyValueObservation?
    @ObservationIgnored var itemStatusObserver: NSKeyValueObservation?
    @ObservationIgnored var timeControlStatusObserver: NSKeyValueObservation?
    @ObservationIgnored var heldSeekTargetTimestamp: CFAbsoluteTime = 0
    @ObservationIgnored var lastInfoSecond = -1
    @ObservationIgnored var nowPlayingArtworkTask: Task<Void, Never>?
    @ObservationIgnored var systemMediaActivationObserver: NSObjectProtocol?
    @ObservationIgnored var hasReportedFailure = false

    var hasLoadedItem: Bool {
        engineKind == .mpv ? mpvEngine.isLoaded : avPlayer?.currentItem != nil
    }

    @ObservationIgnored var isScrubbing = false

    @ObservationIgnored var pendingSeekTime: Double?

    @ObservationIgnored var mpvStreamOffset: Double = 0

    @ObservationIgnored var heldSeekTarget: Double?

    @ObservationIgnored var mpvRestartStepped = false

    @ObservationIgnored var mpvSeekRestartActive = false

    @ObservationIgnored var mpvLoadGeneration = 0

    @ObservationIgnored var isSeekInFlight = false

    @ObservationIgnored var seekRequestID = 0

    var shouldTrustMPVEngineDuration: Bool {
        shouldTrustMPVEngineDuration(mpvEngine.duration)
    }

    func shouldTrustMPVEngineDuration(_ candidateDuration: Double) -> Bool {
        guard engineKind == .mpv, mpvStreamOffset == 0, candidateDuration > 0 else { return false }
        let meta = Double(currentSong?.duration ?? 0)
        guard meta > 0 else { return true }
        guard !currentSourceIsRemoteTranscode else { return false }
        let isSeekableOrLocal = mpvEngine.isSeekable
            || currentSourceURL == nil
            || currentSourceURL?.isFileURL == true
        return isSeekableOrLocal && candidateDuration >= meta * 0.8
    }

    func effectiveDuration(mpvDuration: Double) -> Double {
        if shouldTrustMPVEngineDuration(mpvDuration) {
            return mpvDuration
        }
        let meta = Double(currentSong?.duration ?? 0)
        if meta > 0 { return meta }
        return mpvDuration > 0 ? mpvDuration : duration
    }

    var trackDuration: Double {
        effectiveDuration(mpvDuration: mpvEngine.duration)
    }

    init() {
        setUpMPVEngine()
        setupSystemMediaLifecycle()
    }

    deinit {
        crossfadeTimer?.invalidate()
        crossfadePreloadTask?.cancel()
        nowPlayingArtworkTask?.cancel()
        bufferingWatchdogTask?.cancel()
        remoteStreamRecoveryTask?.cancel()
        if let token = timeObserverToken, let avPlayer = self.avPlayer {
            avPlayer.removeTimeObserver(token)
        }
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = systemMediaActivationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        statusObserver?.invalidate()
        itemStatusObserver?.invalidate()
        timeControlStatusObserver?.invalidate()

        for (command, target) in remoteCommandTargets {
            command.removeTarget(target)
        }
    }

    func setQueue(
        _ songs: [SubsonicSong],
        startAt index: Int = 0,
        autoPlay: Bool = true,
        recordHistory: Bool = true,
        context: PlaybackContext? = nil
    ) {
        resetPreloadedNext()
        guard !songs.isEmpty else {
            stop()
            queue = []
            currentIndex = 0
            shuffleState.originalQueue = []
            shuffle = false
            shufflePreferenceEnabled = false
            playbackContext = nil
            return
        }
        playbackContext = context
        let shouldShuffle = shufflePreferenceEnabled
        shuffleState.originalQueue = []
        shuffle = false
        queue = songs
        currentIndex = min(max(index, 0), songs.count - 1)
        if shouldShuffle { setShuffleEnabled(true) }
        startCurrent(autoPlay: autoPlay, recordHistory: recordHistory)
    }

    func jump(to index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        startCurrent()
    }

    func cycleRepeat() {
        let next: RepeatMode = switch repeatMode {
        case .off: .all
        case .all: .one
        case .one: .off
        }
        setRepeatMode(next)
    }

    func startCurrent(autoPlay: Bool = true, recordHistory: Bool = true) {
        cancelCrossfade()
        crossfadeFailedSongID = nil
        resetRemoteStreamRecovery()
        currentSourceURL = nil
        guard let song = currentSong else { return }
        mpvLoadGeneration += 1
        if promotePreloadedMPVTrack(for: song, autoPlay: autoPlay, recordHistory: recordHistory) { return }
        resetPreloadedNext()
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        avPlayer?.pause()
        avPlayer?.replaceCurrentItem(with: nil)
        mpvEngine.stop(releaseExclusive: !autoPlay)
        isPlaying = autoPlay
        lastError = nil
        hasReportedFailure = false
        isLoading = true
        isBuffering = false
        currentTime = 0
        duration = 0
        mpvStreamOffset = 0
        resetSeekState()
        if recordHistory {
            appendHistory(song)
        }
        updateNowPlayingInfo()
        onTrackRequest?(song)
    }

    func appendHistory(_ song: SubsonicSong) {
        history.append(song)
        if history.count > 500 {
            history.removeFirst(history.count - 500)
        }
    }

    func clearHistory() {
        history = []
    }

    func cancelStreamRecord() {
        mpvEngine.cancelStreamRecord()
    }

    func playMPV(_ url: URL, streamRecordURL: URL? = nil) {
        cancelCrossfade()
        crossfadeFailedSongID = nil
        resetRemoteStreamRecovery()
        mpvFallbackError = nil
        currentSourceURL = url
        engineKind = .mpv
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        avPlayer?.pause()
        avPlayer?.replaceCurrentItem(with: nil)
        lastError = nil
        hasReportedFailure = false
        isBuffering = true
        duration = Double(currentSong?.duration ?? 0)
        let targetSeek = pendingSeekTime ?? (currentTime > 0 ? currentTime : nil)
        resetSeekState()
        currentTime = targetSeek ?? 0
        pendingSeekTime = targetSeek
        heldSeekTarget = targetSeek
        if targetSeek != nil { heldSeekTargetTimestamp = CFAbsoluteTimeGetCurrent() }
        mpvStreamOffset = 0
        loadMPVStream(url: url, streamRecordURL: streamRecordURL)
    }
}

extension Player {
    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        setRemoteCommandsEnabled(true, in: center)
        remoteCommandTargets = [
            (center.playCommand, center.playCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.resume() }
                return .success
            }),
            (center.pauseCommand, center.pauseCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.pause() }
                return .success
            }),
            (center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.togglePlayPause() }
                return .success
            }),
            (center.nextTrackCommand, center.nextTrackCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.next() }
                return .success
            }),
            (center.previousTrackCommand, center.previousTrackCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.previous() }
                return .success
            }),
            (center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { [weak self] event in
                guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                Task { @MainActor in self?.seek(to: event.positionTime) }
                return .success
            })
        ]
    }

    private func setupSystemMediaLifecycle() {
        systemMediaActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.restoreSystemMediaControls()
            }
        }
    }

    func configureMediaKeys(enabled: Bool) {
        mediaKeysEnabled = enabled
        let center = MPRemoteCommandCenter.shared()
        if enabled {
            if remoteCommandTargets.isEmpty {
                setupRemoteCommands()
            } else {
                setRemoteCommandsEnabled(true, in: center)
            }
            updateNowPlayingInfo()
        } else {
            for (command, target) in remoteCommandTargets {
                command.removeTarget(target)
            }
            remoteCommandTargets.removeAll()
            setRemoteCommandsEnabled(false, in: center)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
    }

    func restoreSystemMediaControls() {
        guard mediaKeysEnabled else { return }
        if remoteCommandTargets.isEmpty {
            setupRemoteCommands()
        } else {
            setRemoteCommandsEnabled(true, in: MPRemoteCommandCenter.shared())
        }
        updateNowPlayingInfo()
    }

    private func setRemoteCommandsEnabled(_ enabled: Bool, in center: MPRemoteCommandCenter) {
        center.playCommand.isEnabled = enabled
        center.pauseCommand.isEnabled = enabled
        center.togglePlayPauseCommand.isEnabled = enabled
        center.nextTrackCommand.isEnabled = enabled
        center.previousTrackCommand.isEnabled = enabled
        center.changePlaybackPositionCommand.isEnabled = enabled
    }

    #if DEBUG
    func setEngineKindForTesting(_ kind: EngineKind) {
        engineKind = kind
    }
    #endif
}
