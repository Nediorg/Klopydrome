import Foundation
import NavidromeClient
import AVFoundation

extension Player {
    /// Precise seek. When the current item isn't loaded yet (buffering a new
    /// stream), the target is remembered and applied as soon as the track is
    /// ready, so the request is never silently dropped.
    ///
    /// The MPV engine seeks through libmpv, which range-requests the exact byte
    /// offset, so for HTTP streams the reported position lands immediately on
    /// the target. A live transcode is the exception: it has no seekable range,
    /// so a seek crossing the buffered fragment restarts the server transcode
    /// at the target (`timeOffset`). AVPlayer's seek is asynchronous: `currentTime`
    /// is set to the target immediately and `isSeekInFlight` blocks the periodic
    /// observer from writing stale positions back while the seek is landing,
    /// otherwise the lyrics (and scrubber) would snap back to the old position
    /// for a few ticks.
    func seek(to time: Double) {
        let maxDuration = trackDuration
        let upperLimit = maxDuration > 1.0 ? max(0, maxDuration - 0.5) : max(0, time)
        let clamped = min(max(0, time), upperLimit)
        defer { updateNowPlayingInfo() }
        cancelCrossfade()

        pendingSeekTime = nil
        if engineKind == .mpv {
            heldSeekTarget = clamped
            heldSeekTargetTimestamp = CFAbsoluteTimeGetCurrent()
            isSeekInFlight = true
            guard mpvEngine.isLoaded else {
                pendingSeekTime = clamped
                currentTime = clamped
                return
            }
            if currentSourceIsRemoteTranscode && !(mpvEngine.isSeekable && mpvStreamOffset == 0) {
                setTranscodeSeek(to: clamped)
                return
            }
            currentTime = clamped
            let accepted = mpvEngine.seek(to: clamped)
            if !accepted {
                pendingSeekTime = clamped
                isSeekInFlight = false
            }
            return
        }

        guard let avPlayer, avPlayer.currentItem != nil else {
            pendingSeekTime = clamped
            currentTime = clamped
            return
        }
        if currentSourceIsRemoteTranscode {
            heldSeekTarget = clamped
            heldSeekTargetTimestamp = CFAbsoluteTimeGetCurrent()
            setAVPTranscodeSeek(to: clamped)
            return
        }
        performAVPlayerSeek(to: clamped, on: avPlayer)
    }

    private func performAVPlayerSeek(to clamped: Double, on avPlayer: AVPlayer) {
        heldSeekTarget = clamped
        heldSeekTargetTimestamp = CFAbsoluteTimeGetCurrent()
        isSeekInFlight = true
        seekRequestID += 1
        let requestID = seekRequestID
        currentTime = clamped
        let target = CMTime(seconds: max(0, clamped - mpvStreamOffset), preferredTimescale: 600)
        avPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.seekRequestID == requestID else { return }
                self.isSeekInFlight = false
            }
        }
    }

    func applyPendingSeekIfNeeded() {
        guard let pendingSeekTime else { return }
        self.pendingSeekTime = nil
        seek(to: pendingSeekTime)
    }

    func resetSeekState(keepPendingSeek: Bool = false, clearScrubbing: Bool = true) {
        isSeekInFlight = false
        heldSeekTarget = nil
        heldSeekTargetTimestamp = 0
        seekRequestID += 1
        mpvSeekRestartActive = false
        mpvRestartStepped = false
        if !keepPendingSeek {
            pendingSeekTime = nil
        }
        if clearScrubbing {
            isScrubbing = false
        }
    }

    func beginScrub() {
        cancelCrossfade()
        resetSeekState(keepPendingSeek: false, clearScrubbing: false)
        isScrubbing = true
    }

    func scrub(to time: Double) {
        let clamped = max(0, time)
        currentTime = clamped
        guard engineKind != .mpv, !currentSourceIsRemoteTranscode else {
            if engineKind == .mpv, !mpvEngine.isLoaded || mpvEngine.isBuffering || !mpvEngine.isSeekable {
                pendingSeekTime = clamped
            }
            if engineKind != .mpv, avPlayer?.currentItem == nil { pendingSeekTime = clamped }
            return
        }
        guard let avPlayer, avPlayer.currentItem != nil else {
            pendingSeekTime = clamped
            return
        }
        let pipeTarget = max(0, clamped - mpvStreamOffset)
        let target = CMTime(seconds: pipeTarget, preferredTimescale: 600)
        avPlayer.seek(to: target, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity)
    }

    func endScrub(at time: Double) {
        isScrubbing = false
        seek(to: time)
    }
}

extension Player {
    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func pause() {
        cancelBufferingWatchdog()
        if let pending = remoteStreamRecoveryTask {
            pending.cancel()
            remoteStreamRecoveryTask = nil
            remoteStreamRetryCount = max(0, remoteStreamRetryCount - 1)
            isLoading = false
        }
        if engineKind == .mpv {
            mpvEngine.pause()
            if isCrossfading {
                crossfadeEngine?.pause()
                pauseCrossfade()
            }
        } else {
            avPlayer?.pause()
        }
        isBuffering = false
        isPlaying = false
        updateNowPlayingInfo()
    }

    func resume() {
        guard let song = currentSong else { return }
        lastError = nil
        hasReportedFailure = false
        if engineKind == .mpv {
            if mpvEngine.isLoaded {
                mpvEngine.play()
                if isCrossfading {
                    crossfadeEngine?.play()
                    resumeCrossfade()
                }
            } else if !isLoading && !mpvSeekRestartActive {
                isPlaying = true
                updateNowPlayingInfo()
                onTrackRequest?(song)
                return
            }
            isPlaying = true
            if isBuffering || isLoading {
                scheduleBufferingWatchdogIfNeeded()
            }
            updateNowPlayingInfo()
            return
        }
        guard let avPlayer, avPlayer.currentItem != nil else {
            isPlaying = true
            updateNowPlayingInfo()
            onTrackRequest?(song)
            return
        }
        avPlayer.play()
        isPlaying = true
        updateNowPlayingInfo()
    }

    func stop() {
        mpvLoadGeneration += 1
        resetRemoteStreamRecovery()
        cancelCrossfade()
        resetPreloadedNext()
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        avPlayer?.pause()
        avPlayer?.replaceCurrentItem(with: nil)
        mpvEngine.stop()

        isPlaying = false
        isLoading = false
        isBuffering = false
        isCaching = false
        currentTime = 0
        duration = 0
        mpvStreamOffset = 0
        resetSeekState()
        playbackContext = nil
        updateNowPlayingInfo()
    }

    func setRepeatMode(_ mode: RepeatMode) {
        guard repeatMode != mode else { return }
        repeatMode = mode
        if mode == .one {
            cancelCrossfade()
        }
        resetPreloadedNext()
        syncPreloadedNextWithQueue()
        updateNowPlayingInfo()
    }

    func adjustVolume(by delta: Float) {
        volume = min(max(volume + delta, 0), 1)
    }

    private func seekToStartOrReset() {
        if hasLoadedItem {
            seek(to: 0)
        } else {
            resetSeekState()
            currentTime = 0
        }
    }

    func next() {
        guard hasQueue else { return }
        if currentIndex < queue.count - 1 {
            currentIndex += 1
            startCurrent()
        } else if repeatMode == .all {
            currentIndex = 0
            startCurrent()
        } else {
            seekToStartOrReset()
            pause()
        }
    }

    func skip(by seconds: Double) {
        guard hasQueue, trackDuration > 0 else { return }
        let baseTime = pendingSeekTime ?? currentTime
        seek(to: min(max(baseTime + seconds, 0), trackDuration))
    }

    func previous() {
        guard hasQueue else { return }
        if currentTime > 5 {
            seek(to: 0)
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
            startCurrent()
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            startCurrent()
        } else {
            seekToStartOrReset()
        }
    }

    func trackDidFinish() {
        if repeatMode == .one {
            if engineKind == .mpv && (!mpvEngine.isLoaded || mpvEngine.isEnded) {
                currentTime = 0
                resetSeekState()
                startCurrent(autoPlay: true, recordHistory: false)
            } else {
                seek(to: 0)
                resume()
            }
            return
        }
        let hasPreloaded = hasLoadedPreloadForNextTrack
        if engineKind == .mpv && !hasPreloaded {
            mpvEngine.stop()
        }
        next()
    }
}

extension Player {
    func formattedCurrentTime() -> String {
        Self.format(seconds: currentTime)
    }

    func formattedRemainingTime() -> String {
        guard trackDuration > 0 else { return "--:--" }
        let remaining = max(0, trackDuration - currentTime)
        return "-\(Self.format(seconds: remaining))"
    }

    static func format(seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours):" + two(minutes) + ":" + two(secs)
        }
        return "\(minutes):" + two(secs)
    }

    @inline(__always) static func two(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
