import Foundation
import AVFoundation
import NavidromeClient
import Libmpv

/// Audio playback engine backed by libmpv (via MPVKit).
///
/// mpv owns decoding, sample-rate conversion, gapless concatenation and
/// HTTP-range seeking, so it plays local files and streamed Subsonic tracks
/// without the hand-rolled `AVAudioPlayerNode` feeder that stuttered under
/// main-thread or network pressure. The engine is fully headless: `vo=null`
/// and CoreAudio output require no view. The SwiftUI/lyric clock is driven by
/// mpv's `time-pos` property (observed through the libmpv event loop), and
/// track-end is detected via `MPV_EVENT_END_FILE` with reason `EOF`.
@MainActor
final class MPVPlaybackEngine {
    var mpv: OpaquePointer?

    private let pump = EventPump()

    var isLoaded = false
    var isPlaying = false
    var isEnded = false
    var isBuffering = false
    var hasAppendedTrack = false
    var appendedURL: URL?
    var didAdvanceToAppendedTrack = false

    var isSeekable = false
    var duration: Double = 0

    var activeEntryID: Int64?
    var appendedEntryID: Int64?
    var finishedHeadEntryID: Int64?
    var lastEndedReachedTime: Double = 0
    var lastEndedDuration: Double = 0
    var currentTrackReplayGain: SubsonicReplayGain?
    var appendedTrackReplayGain: SubsonicReplayGain?

    var volume: Float = 1.0 {
        didSet { applyVolume() }
    }

    var replayGainMode: ReplayGainMode = .off {
        didSet { applyReplayGain() }
    }

    var replayGainPreampDB: Float = PlaybackLoudness.defaultPreampDB {
        didSet { applyReplayGain() }
    }

    var silenceTrimMode: SilenceTrimMode = .off {
        didSet { applyAudioFilter() }
    }

    var audioOutputDeviceUID: String? {
        didSet {
            guard audioOutputDeviceUID != oldValue else { return }
            applyAudioOutputDevice()
        }
    }

    var audioExclusiveMode = false {
        didSet {
            guard audioExclusiveMode != oldValue else { return }
            applyAudioExclusiveMode()
        }
    }

    private var appliedExclusiveAudio = false

    var shouldHoldExclusiveAudio: Bool {
        audioExclusiveMode && isPlaying
    }

    var onTrackEnded: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var onFailureCode: ((String) -> Void)?
    var onTimeUpdate: ((Double) -> Void)?
    var onDurationUpdate: ((Double) -> Void)?
    var onBufferingUpdate: ((Bool) -> Void)?
    struct StreamRecordCompletion {
        let url: URL
        let reachedTime: Double
        let streamDuration: Double
    }

    var onStreamRecordFinished: ((StreamRecordCompletion) -> Void)?
    var onFileLoaded: (() -> Void)?
    var onSeekableUpdate: ((Bool) -> Void)?

    var isPausedForCache = false
    var streamRecordURL: URL?
    var streamRecordIsContiguous = false

    var currentTimeValue: Double = 0
    private var hasRetainedWakeupPump = false

    private var isDestroyed = false

    deinit {
        if let url = streamRecordURL {
            try? FileManager.default.removeItem(at: url)
        }
        guard let mpv else { return }
        let releaseExclusive = appliedExclusiveAudio
        mpv_set_wakeup_callback(mpv, nil, nil)
        pump.finish()
        mpv_terminate_destroy(mpv)
        if releaseExclusive {
            AudioOutputDevices.releaseHogModeIfHeld()
        }
        if hasRetainedWakeupPump {
            hasRetainedWakeupPump = false
            Unmanaged.passUnretained(pump).release()
        }
    }

    func destroyAsync() {
        isDestroyed = true
        pump.detachEngine()
        guard let handle = mpv else { return }
        mpv = nil
        let releaseExclusive = appliedExclusiveAudio
        appliedExclusiveAudio = false
        mpv_set_wakeup_callback(handle, nil, nil)
        let localPump = pump
        let retained = hasRetainedWakeupPump
        hasRetainedWakeupPump = false
        let recordURL = streamRecordURL
        streamRecordURL = nil
        Task.detached(priority: .utility) {
            if let recordURL {
                try? FileManager.default.removeItem(at: recordURL)
            }
            localPump.finish()
            mpv_terminate_destroy(handle)
            if releaseExclusive {
                AudioOutputDevices.releaseHogModeIfHeld()
            }
            if retained {
                Unmanaged.passUnretained(localPump).release()
            }
        }
    }

    private func ensureMpv() throws {
        guard !isDestroyed else { throw CancellationError() }
        guard mpv == nil else { return }
        guard let handle = mpv_create() else {
            throw NSError(domain: "MPVPlaybackEngine", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to create mpv context".localized])
        }
        mpv = handle
        pump.attachEngine(self)
        pump.configure(mpv: handle)
        configureAudioOptions(handle)
        configureNetworkOptions(handle)

        mpv_observe_property(mpv, EventPump.ObservedProperty.timePos.rawValue, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, EventPump.ObservedProperty.duration.rawValue, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, EventPump.ObservedProperty.seekable.rawValue, "seekable", MPV_FORMAT_FLAG)
        mpv_observe_property(mpv, EventPump.ObservedProperty.pausedForCache.rawValue, "paused-for-cache", MPV_FORMAT_FLAG)
        let pumpPtr = Unmanaged.passRetained(pump).toOpaque()
        hasRetainedWakeupPump = true
        mpv_set_wakeup_callback(mpv, MPVPlaybackEngine.wakeup, pumpPtr)

        if mpv_initialize(mpv) < 0 {
            mpv_set_wakeup_callback(mpv, nil, nil)
            pump.detachEngine()
            pump.finish()
            mpv_terminate_destroy(mpv)
            mpv = nil
            if hasRetainedWakeupPump {
                hasRetainedWakeupPump = false
                Unmanaged.passUnretained(pump).release()
            }
            throw NSError(domain: "MPVPlaybackEngine", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to initialize mpv".localized])
        }
        applyVolume()
        applyAudioFilter()
    }
    private static let wakeup: @convention(c) (UnsafeMutableRawPointer?) -> Void = { ctx in
        guard let ctx else { return }
        let pump = Unmanaged<EventPump>.fromOpaque(ctx).takeUnretainedValue()
        pump.scheduleDrain()
    }

    func load(
        url: URL,
        streamRecordURL: URL? = nil,
        replayGain: SubsonicReplayGain? = nil,
        httpCookieHeader: String? = nil,
        autoPlay: Bool = false
    ) async throws {
        isPlaying = autoPlay
        try ensureMpv()
        currentTrackReplayGain = replayGain
        configureStreamRecord(streamRecordURL)
        applyHTTPHeaderFields(url.isFileURL ? nil : httpCookieHeader)
        activeEntryID = nil
        appendedEntryID = nil
        finishedHeadEntryID = nil
        lastEndedReachedTime = 0
        lastEndedDuration = 0
        hasAppendedTrack = false
        appendedURL = nil
        didAdvanceToAppendedTrack = false
        isLoaded = false
        isEnded = false
        updateBuffering(true)
        isSeekable = false
        currentTimeValue = 0
        duration = 0
        setPaused(!autoPlay)

        let options = buildLoadfileOptions(streamRecordURL: streamRecordURL, replayGain: replayGain)
        activeEntryID = mpvCommandEntryID(["loadfile", url.absoluteString, "replace", "-1", options])
    }

    func buildLoadfileOptions(streamRecordURL: URL?, replayGain: SubsonicReplayGain?) -> String {
        let fallbackValue: String
        if replayGainMode == .off {
            fallbackValue = "0"
        } else if let fallbackDB = PlaybackLoudness.fallbackGainDB(
            mode: replayGainMode,
            preampDB: replayGainPreampDB,
            replayGain: replayGain
        ) {
            fallbackValue = PlaybackLoudness.formatDecibels(fallbackDB)
        } else {
            fallbackValue = PlaybackLoudness.formatDecibels(PlaybackLoudness.clampPreamp(replayGainPreampDB))
        }
        var parts = ["replaygain-fallback=\(fallbackValue)"]
        if let path = streamRecordURL?.path, !path.isEmpty {
            if path.contains(",") || path.contains("=") || path.contains("%") {
                parts.append("stream-record=%\(path.utf8.count)%\(path)")
            } else {
                parts.append("stream-record=\(path)")
            }
        } else {
            parts.append("stream-record=")
        }
        return parts.joined(separator: ",")
    }

    #if DEBUG
    func setIsLoadedForTesting(_ loaded: Bool) {
        isLoaded = loaded
    }

    func setHasAppendedTrackForTesting(_ value: Bool, url: URL? = nil) {
        hasAppendedTrack = value
        appendedURL = url
    }

    func setDidAdvanceToAppendedTrackForTesting(_ value: Bool) {
        didAdvanceToAppendedTrack = value
    }

    func setIsPlayingForTesting(_ value: Bool) {
        isPlaying = value
    }

    func setEntryIDsForTesting(active: Int64?, appended: Int64?) {
        activeEntryID = active
        appendedEntryID = appended
    }

    func propertyStringForTesting(_ name: String) -> String? {
        guard let mpv, let raw = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(raw) }
        return String(cString: raw)
    }
    #endif

    func configureStreamRecord(_ url: URL?) {
        clearStreamRecord(removeFile: true)
        streamRecordURL = url
        streamRecordIsContiguous = url != nil
    }

    func clearStreamRecord(removeFile: Bool) {
        let url = streamRecordURL
        streamRecordURL = nil
        streamRecordIsContiguous = false
        if removeFile, let url { try? FileManager.default.removeItem(at: url) }
        guard let mpv else { return }
        mpv_set_property_string(mpv, "stream-record", "")
    }

    // MARK: - mpv command/property helpers
    private func withMPVArgs(_ parts: [String], _ body: (UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32) -> Int32 {
        let cArgs = parts.map { strdup($0) }
        defer { cArgs.forEach { if let ptr = $0 { free(ptr) } } }
        var args: [UnsafePointer<CChar>?] = cArgs.map { $0.map { UnsafePointer($0) } }
        args.append(nil)
        return args.withUnsafeMutableBufferPointer { buffer in
            body(buffer.baseAddress)
        }
    }

    @discardableResult
    func mpvCommand(_ parts: [String]) -> Int32 {
        guard let mpv else { return -1 }
        return withMPVArgs(parts) { argv in
            mpv_command(mpv, argv)
        }
    }

    func mpvCommandEntryID(_ parts: [String]) -> Int64? {
        guard let mpv else { return nil }
        var result = mpv_node()
        let status = withMPVArgs(parts) { argv in
            mpv_command_ret(mpv, argv, &result)
        }
        guard status >= 0 else { return nil }
        defer { mpv_free_node_contents(&result) }
        guard result.format == MPV_FORMAT_NODE_MAP,
              let list = result.u.list,
              list.pointee.num > 0,
              let keys = list.pointee.keys,
              let values = list.pointee.values else {
            return nil
        }
        for index in 0..<Int(list.pointee.num) {
            guard let keyPtr = keys[index] else { continue }
            if strcmp(keyPtr, "playlist_entry_id") == 0, values[index].format == MPV_FORMAT_INT64 {
                return values[index].u.int64
            }
        }
        return nil
    }

    func setPaused(_ paused: Bool) {
        guard let mpv else { return }
        if !paused {
            applyAudioExclusiveMode()
        }
        var flag: Int32 = paused ? 1 : 0
        mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag)
        if paused {
            applyAudioExclusiveMode()
        }
    }
}

extension MPVPlaybackEngine {
    func applyReplayGain() {
        guard let mpv else { return }
        mpv_set_property_string(mpv, "replaygain", replayGainMode.mpvValue)
        let preamp = PlaybackLoudness.formatDecibels(replayGainPreampDB)
        mpv_set_property_string(mpv, "replaygain-preamp", replayGainMode == .off ? "0" : preamp)
        let fallback = replayGainMode == .off ? "0" : (
            PlaybackLoudness.fallbackGainDB(
                mode: replayGainMode,
                preampDB: replayGainPreampDB,
                replayGain: currentTrackReplayGain
            ).map { PlaybackLoudness.formatDecibels($0) } ?? preamp
        )
        mpv_set_property_string(mpv, "replaygain-fallback", fallback)
    }

    func applyAudioFilter() {
        guard let mpv else { return }
        let filter = silenceTrimMode.mpvAudioFilterOption() ?? ""
        mpv_set_property_string(mpv, "af", filter)
    }

    func applyVolume() {
        guard let mpv else { return }
        let control = PlaybackVolume.mpvControl(forOutputGain: volume)
        var scaled = Double(control) * 100
        mpv_set_property(mpv, "volume", MPV_FORMAT_DOUBLE, &scaled)
    }

    func applyHTTPHeaderFields(_ cookieHeader: String?) {
        guard let mpv else { return }
        guard let cookieHeader, !cookieHeader.isEmpty else {
            var emptyList = mpv_node_list()
            emptyList.num = 0
            emptyList.values = nil
            emptyList.keys = nil
            withUnsafeMutablePointer(to: &emptyList) { listPtr in
                var node = mpv_node()
                node.format = MPV_FORMAT_NODE_ARRAY
                node.u.list = listPtr
                _ = mpv_set_property(mpv, "http-header-fields", MPV_FORMAT_NODE, &node)
            }
            return
        }
        guard let headerCStr = strdup("Cookie: \(cookieHeader)") else { return }
        defer { free(headerCStr) }
        var element = mpv_node()
        element.format = MPV_FORMAT_STRING
        element.u.string = headerCStr
        withUnsafeMutablePointer(to: &element) { elementPtr in
            var nodeList = mpv_node_list()
            nodeList.num = 1
            nodeList.values = elementPtr
            nodeList.keys = nil
            withUnsafeMutablePointer(to: &nodeList) { listPtr in
                var rootNode = mpv_node()
                rootNode.format = MPV_FORMAT_NODE_ARRAY
                rootNode.u.list = listPtr
                _ = mpv_set_property(mpv, "http-header-fields", MPV_FORMAT_NODE, &rootNode)
            }
        }
    }

    func applyAudioOutputDevice() {
        guard let mpv else { return }
        let wasExclusive = appliedExclusiveAudio
        if wasExclusive {
            mpv_set_property_string(mpv, "audio-exclusive", "no")
            AudioOutputDevices.releaseHogModeIfHeld()
        }
        mpv_set_property_string(
            mpv,
            "audio-device",
            AudioOutputDevices.resolvedMPVDeviceOption(for: audioOutputDeviceUID)
        )
        if wasExclusive {
            mpv_set_property_string(mpv, "audio-exclusive", "yes")
        }
    }

    func applyAudioExclusiveMode() {
        guard let mpv else { return }
        mpv_set_property_string(mpv, "gapless-audio", audioExclusiveMode ? "weak" : "yes")
        let holdExclusive = shouldHoldExclusiveAudio
        guard holdExclusive != appliedExclusiveAudio else { return }
        appliedExclusiveAudio = holdExclusive
        mpv_set_property_string(mpv, "audio-exclusive", holdExclusive ? "yes" : "no")
        if !holdExclusive {
            AudioOutputDevices.releaseHogModeIfHeld()
        }
    }
}

private extension MPVPlaybackEngine {
    func configureAudioOptions(_ handle: OpaquePointer) {
        mpv_set_option_string(handle, "vo", "null")
        mpv_set_option_string(handle, "ao", "coreaudio")
        mpv_set_option_string(
            handle,
            "audio-device",
            AudioOutputDevices.resolvedMPVDeviceOption(for: audioOutputDeviceUID)
        )
        let holdExclusive = shouldHoldExclusiveAudio
        appliedExclusiveAudio = holdExclusive
        mpv_set_option_string(handle, "audio-exclusive", holdExclusive ? "yes" : "no")
        mpv_set_option_string(handle, "audio-format", "float")
        mpv_set_option_string(handle, "input-media-keys", "no")
        mpv_set_option_string(handle, "gapless-audio", audioExclusiveMode ? "weak" : "yes")
        mpv_set_option_string(handle, "prefetch-playlist", "yes")
        mpv_set_option_string(handle, "terminal", "no")
        mpv_set_option_string(handle, "msg-level", "all=warn")
        for option in PlaybackLoudness.mpvOptions(
            replayGainMode: replayGainMode,
            preampDB: replayGainPreampDB,
            silenceTrimMode: silenceTrimMode
        ) where option.name != "af" {
            mpv_set_option_string(handle, option.name, option.value)
        }
        mpv_set_option_string(handle, "pause", "yes")
    }

    func configureNetworkOptions(_ handle: OpaquePointer) {
        mpv_set_option_string(
            handle,
            "stream-lavf-o",
            "reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5"
        )
        mpv_set_option_string(handle, "network-timeout", "10")
        mpv_set_option_string(handle, "demuxer-max-bytes", "32MiB")
        mpv_set_option_string(handle, "demuxer-max-back-bytes", "8MiB")
        mpv_set_option_string(handle, "cache-secs", "300")
    }
}
