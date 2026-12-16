import Foundation
import Libmpv
import NavidromeClient

extension MPVPlaybackEngine {
    func append(url: URL, replayGain: SubsonicReplayGain? = nil, httpCookieHeader: String? = nil) {
        hasAppendedTrack = true
        appendedURL = url
        appendedTrackReplayGain = replayGain
        guard mpv != nil else {
            appendedEntryID = nil
            return
        }
        if !url.isFileURL {
            applyHTTPHeaderFields(httpCookieHeader)
        }
        let options = buildLoadfileOptions(streamRecordURL: nil, replayGain: replayGain)
        appendedEntryID = mpvCommandEntryID(["loadfile", url.absoluteString, "append", "-1", options])
    }

    func clearAppended() {
        let targetEntryID = appendedEntryID
        hasAppendedTrack = false
        appendedURL = nil
        appendedEntryID = nil
        appendedTrackReplayGain = nil
        didAdvanceToAppendedTrack = false
        guard mpv != nil else { return }
        if let targetEntryID, let index = playlistIndex(forEntryID: targetEntryID) {
            mpvCommand(["playlist-remove", String(index)])
        } else if let activeEntryID, currentPlaylistEntryID() == activeEntryID {
            mpvCommand(["playlist-clear"])
        }
    }

    func pruneFinishedHead() {
        didAdvanceToAppendedTrack = false
        guard let headID = finishedHeadEntryID else { return }
        guard mpv != nil else {
            finishedHeadEntryID = nil
            return
        }
        if headID != activeEntryID, let index = playlistIndex(forEntryID: headID) {
            let currentPos = readInt64Property("playlist-pos")
            if currentPos != index {
                finishedHeadEntryID = nil
                mpvCommand(["playlist-remove", String(index)])
            }
            return
        }
        finishedHeadEntryID = nil
    }

    @discardableResult
    func skipToAppendedTrack(autoPlay: Bool) -> Bool {
        clearStreamRecord(removeFile: true)
        let targetEntryID = appendedEntryID
        appendedEntryID = nil
        hasAppendedTrack = false
        appendedURL = nil
        currentTrackReplayGain = appendedTrackReplayGain
        appendedTrackReplayGain = nil
        didAdvanceToAppendedTrack = false
        guard mpv != nil else {
            isLoaded = false
            isEnded = false
            currentTimeValue = 0
            duration = 0
            isSeekable = false
            return true
        }
        guard let targetEntryID else {
            activeEntryID = nil
            isLoaded = false
            isEnded = false
            return false
        }
        if currentPlaylistEntryID() == targetEntryID {
            activeEntryID = targetEntryID
            isEnded = false
            isPlaying = autoPlay
            setPaused(!autoPlay)
            syncLoadedStateFromMPV(entryID: targetEntryID)
            return true
        }
        guard let index = playlistIndex(forEntryID: targetEntryID) else {
            activeEntryID = nil
            isLoaded = false
            isEnded = false
            return false
        }
        activeEntryID = targetEntryID
        isLoaded = false
        isEnded = false
        currentTimeValue = 0
        duration = 0
        isSeekable = false
        setInt64Property("playlist-pos", value: index)
        isPlaying = autoPlay
        setPaused(!autoPlay)
        updateBuffering(autoPlay)
        return true
    }

    private func syncLoadedStateFromMPV(entryID: Int64) {
        guard let mpv else { return }
        var d: Double = 0
        if mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &d) >= 0, d.isFinite, d > 0 {
            setDuration(d, entryID: entryID)
            isLoaded = true
        }
        var seekFlag: Int32 = 0
        if mpv_get_property(mpv, "seekable", MPV_FORMAT_FLAG, &seekFlag) >= 0 {
            setSeekable(seekFlag != 0, entryID: entryID)
        }
    }

    private func readInt64Property(_ name: String) -> Int64? {
        guard let mpv else { return nil }
        var value: Int64 = 0
        guard mpv_get_property(mpv, name, MPV_FORMAT_INT64, &value) >= 0 else { return nil }
        return value
    }

    private func setInt64Property(_ name: String, value: Int64) {
        guard let mpv else { return }
        var mutable = value
        mpv_set_property(mpv, name, MPV_FORMAT_INT64, &mutable)
    }

    private func currentPlaylistEntryID() -> Int64? {
        guard let pos = readInt64Property("playlist-pos"), pos >= 0 else { return nil }
        return readInt64Property("playlist/\(pos)/id")
    }

    private func playlistIndex(forEntryID targetID: Int64) -> Int64? {
        guard let count = readInt64Property("playlist-count"), count > 0 else { return nil }
        for index in 0..<count where readInt64Property("playlist/\(index)/id") == targetID {
            return index
        }
        return nil
    }

    func play() {
        isPlaying = true
        setPaused(false)
        updateBuffering(isPausedForCache)
    }

    func pause() {
        isPlaying = false
        updateBuffering(false)
        setPaused(true)
    }

    func stop(releaseExclusive: Bool = true) {
        clearStreamRecord(removeFile: true)
        activeEntryID = nil
        appendedEntryID = nil
        hasAppendedTrack = false
        appendedURL = nil
        didAdvanceToAppendedTrack = false
        isLoaded = false
        isPlaying = false
        isEnded = false
        isPausedForCache = false
        isSeekable = false
        updateBuffering(false)
        mpvCommand(["stop"])
        if releaseExclusive {
            applyAudioExclusiveMode()
        }
        currentTimeValue = 0
        duration = 0
    }

    @discardableResult
    func seek(to seconds: Double) -> Bool {
        guard isLoaded else { return false }
        clearStreamRecord(removeFile: true)
        let clamped = max(0, seconds)
        let status = mpvCommand(["seek", String(clamped), "absolute+exact"])
        if status >= 0 {
            if isPlaying {
                updateBuffering(true)
            }
            currentTimeValue = clamped
            return true
        }
        return false
    }

    var currentTime: Double { currentTimeValue }

    func cancelStreamRecord() {
        clearStreamRecord(removeFile: true)
    }
}
