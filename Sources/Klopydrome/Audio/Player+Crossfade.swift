import Foundation
import NavidromeClient

extension Player {
    func configureCrossfade(enabled: Bool, fadeDuration: Double, applyToAlbums: Bool) {
        crossfadeEnabled = enabled
        crossfadeDuration = CrossfadeMath.clampDuration(fadeDuration)
        crossfadeApplyToAlbums = applyToAlbums
        if !enabled {
            cancelCrossfade()
        } else if let next = nextSongForPreloading, shouldCrossfade(to: next) {
            resetPreloadedNext()
        }
    }

    func shouldCrossfade(to next: SubsonicSong) -> Bool {
        guard crossfadeEnabled, !audioExclusiveMode, engineKind == .mpv, repeatMode != .one else { return false }
        if let nextDuration = next.duration, nextDuration > 0, Double(nextDuration) <= crossfadeDuration + 2 {
            return false
        }
        return crossfadeApplyToAlbums || !Self.isSameAlbum(currentSong, next)
    }

    static func isSameAlbum(_ lhs: SubsonicSong?, _ rhs: SubsonicSong?) -> Bool {
        guard let lhs, let rhs else { return false }
        if let lhsID = lhs.albumId, !lhsID.isEmpty,
           let rhsID = rhs.albumId, !rhsID.isEmpty {
            return lhsID == rhsID
        }
        if let lhsParent = lhs.parent, !lhsParent.isEmpty,
           let rhsParent = rhs.parent, !rhsParent.isEmpty {
            return lhsParent == rhsParent
        }
        if let lhsAlbum = lhs.album?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let rhsAlbum = rhs.album?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !lhsAlbum.isEmpty, lhsAlbum == rhsAlbum {
            let lhsArtist = (lhs.artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rhsArtist = (rhs.artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lhsArtist == rhsArtist
        }
        return false
    }

    func evaluateCrossfade(at currentTime: Double) {
        guard !isCrossfading, engineKind == .mpv, isPlaying, !isScrubbing,
              trackDuration > crossfadeDuration + 2,
              let next = nextSongForPreloading,
              shouldCrossfade(to: next) else {
            return
        }
        let remaining = trackDuration - currentTime
        let prepareLead = max(crossfadeDuration + 8, 12)
        if remaining <= prepareLead {
            prepareCrossfadeEngine(for: next)
        }
        guard !isSeekInFlight else { return }
        if remaining <= crossfadeDuration,
           let engine = crossfadeEngine,
           crossfadeNextSongID == next.id,
           engine.isLoaded {
            startCrossfade(to: next, remaining: remaining)
        }
    }

    func applyMPVVolumes() {
        guard isCrossfading, let active = activeCrossfade else {
            mpvEngine.volume = outputGain
            return
        }
        let referenceTime = active.pausedAt ?? CFAbsoluteTimeGetCurrent()
        let elapsed = max(0, referenceTime - active.startTime)
        let gains = CrossfadeMath.gains(progress: elapsed / max(0.1, active.duration))
        mpvEngine.volume = outputGain * gains.outgoing
        crossfadeEngine?.volume = outputGain * gains.incoming
    }

    func resetCrossfadePreload() {
        crossfadePreloadGeneration += 1
        crossfadePreloadTask?.cancel()
        crossfadePreloadTask = nil
        if let engine = crossfadeEngine {
            clearCallbacks(on: engine)
            engine.stop()
            engine.destroyAsync()
            crossfadeEngine = nil
        }
        crossfadeNextSongID = nil
        crossfadeSourceURL = nil
    }

    func crossfadeTrackProgress(at now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> Double {
        guard isCrossfading, let active = activeCrossfade else { return 0 }
        let total = trackDuration
        guard total > 0 else {
            let ref = active.pausedAt ?? now
            return CrossfadeMath.progress(elapsed: ref - active.startTime, duration: active.duration)
        }
        let extrapolated: Double
        if active.pausedAt != nil || !isPlaying || isBuffering || lastMPVTimePosTimestamp <= 0 {
            extrapolated = currentTime
        } else {
            let dt = min(0.35, max(0, now - lastMPVTimePosTimestamp))
            extrapolated = currentTime + dt
        }
        let remaining = max(0, total - extrapolated)
        return CrossfadeMath.trackProgress(remaining: remaining, crossfadeDuration: crossfadeDuration)
    }

    func cancelCrossfade() {
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        resetCrossfadePreload()
        lastCrossfadeCompletedNaturally = false
        isCrossfading = false
        activeCrossfade = nil
        crossfadeStepProgress = 0
        mpvEngine.volume = outputGain
    }

    func completeCrossfade() {
        guard isCrossfading, let incoming = crossfadeEngine, let active = activeCrossfade else {
            cancelCrossfade()
            return
        }
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil

        let endedSong = currentSong
        let incomingEnded = incoming.isEnded
        retireOutgoingEngine(mpvEngine)

        mpvEngine = incoming
        crossfadeEngine = nil
        mpvEngine.volume = outputGain
        setUpMPVEngine()

        if let expected = nextQueueIndexForPreloading,
           queue.indices.contains(expected),
           queue[expected].id == active.successorID {
            currentIndex = expected
        } else if let nextIndex = queue.firstIndex(where: { $0.id == active.successorID }) {
            currentIndex = nextIndex
        }
        currentSourceURL = crossfadeSourceURL
        crossfadeSourceURL = nil
        crossfadeNextSongID = nil
        crossfadeFailedSongID = nil
        resetRemoteStreamRecovery()
        mpvLoadGeneration += 1
        mpvStreamOffset = 0
        resetSeekState()
        isLoading = false
        isBuffering = incoming.isBuffering
        currentTime = incoming.currentTimeValue
        duration = 0
        syncDurationFromMPVEngine()
        lastCrossfadeCompletedNaturally = true
        isCrossfading = false
        activeCrossfade = nil
        crossfadeStepProgress = 0
        if let song = currentSong {
            appendHistory(song)
        }
        if let endedSong { onTrackCrossfaded?(endedSong) }
        updateNowPlayingInfo()
        if incomingEnded {
            if !recoverFromPrematureLocalEOFIfNeeded() && !recoverFromPrematureRemoteEOFIfNeeded() {
                onTrackEnded?()
            }
        }
    }

    func pauseCrossfade() {
        guard isCrossfading, activeCrossfade?.pausedAt == nil else { return }
        activeCrossfade?.pausedAt = CFAbsoluteTimeGetCurrent()
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
    }

    func resumeCrossfade() {
        guard isCrossfading, let pausedAt = activeCrossfade?.pausedAt else { return }
        let pausedDuration = max(0, CFAbsoluteTimeGetCurrent() - pausedAt)
        activeCrossfade?.startTime += pausedDuration
        activeCrossfade?.pausedAt = nil
        scheduleCrossfadeTimer()
    }

    private func prepareCrossfadeEngine(for song: SubsonicSong) {
        guard crossfadeNextSongID != song.id,
              crossfadeFailedSongID != song.id,
              let url = onNextTrackPreloadRequest?(song) else {
            return
        }
        resetCrossfadePreload()
        let engine = MPVPlaybackEngine()
        engine.replayGainMode = replayGainMode
        engine.replayGainPreampDB = replayGainPreampDB
        engine.silenceTrimMode = silenceTrimMode
        engine.audioOutputDeviceUID = audioOutputDeviceUID
        engine.audioExclusiveMode = audioExclusiveMode
        engine.volume = 0
        engine.onFileLoaded = { [weak self, weak engine] in
            guard let self, let engine, self.crossfadeEngine === engine else { return }
            self.evaluateCrossfade(at: self.currentTime)
        }
        engine.onFailure = { [weak self, weak engine] _ in
            guard let self, let engine, self.crossfadeEngine === engine else { return }
            self.crossfadeFailedSongID = song.id
            if self.isCrossfading {
                self.cancelCrossfade()
            } else {
                self.resetCrossfadePreload()
            }
        }
        crossfadeEngine = engine
        crossfadeNextSongID = song.id
        crossfadeSourceURL = url
        let generation = crossfadePreloadGeneration
        crossfadePreloadTask = Task { @MainActor [weak self, weak engine] in
            guard !Task.isCancelled,
                  let self,
                  self.crossfadePreloadGeneration == generation,
                  let engine else { return }
            do {
                try await engine.load(
                    url: url,
                    streamRecordURL: nil,
                    replayGain: song.replayGain,
                    httpCookieHeader: self.cookieHeaderProvider?(url)
                )
            } catch {
                guard !Task.isCancelled, self.crossfadeEngine === engine else { return }
                self.crossfadeFailedSongID = song.id
                self.resetCrossfadePreload()
            }
        }
    }

    private func startCrossfade(to next: SubsonicSong, remaining: Double) {
        guard let incoming = crossfadeEngine, incoming.isLoaded, !incoming.isBuffering else { return }
        resetPreloadedNext()
        incoming.volume = 0
        incoming.play()
        let effectiveDuration = CrossfadeMath.effectiveDuration(
            configured: crossfadeDuration,
            remaining: remaining
        )
        activeCrossfade = ActiveCrossfade(
            successorID: next.id,
            startTime: CFAbsoluteTimeGetCurrent(),
            duration: effectiveDuration
        )
        isCrossfading = true
        crossfadeStepProgress = CrossfadeMath.stepProgress(elapsed: 0, duration: effectiveDuration)
        updateNowPlayingInfo()
        scheduleCrossfadeTimer()
    }

    private func scheduleCrossfadeTimer() {
        crossfadeTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tickCrossfade()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        crossfadeTimer = timer
    }

    private func tickCrossfade() {
        guard isCrossfading, isPlaying, var active = activeCrossfade, active.pausedAt == nil else { return }
        if crossfadeEngine?.isEnded == true {
            if (crossfadeEngine?.lastEndedReachedTime ?? 0) > 0 {
                completeCrossfade()
            } else {
                cancelCrossfade()
            }
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        let anyBuffering = mpvEngine.isBuffering || (crossfadeEngine?.isBuffering == true)
        if anyBuffering {
            if active.bufferingPausedAt == nil {
                active.bufferingPausedAt = now
                activeCrossfade = active
            }
            return
        }
        if let bufferingPausedAt = active.bufferingPausedAt {
            active.startTime += max(0, now - bufferingPausedAt)
            active.bufferingPausedAt = nil
            activeCrossfade = active
        }
        let elapsed = now - active.startTime
        let progress = elapsed / max(0.1, active.duration)
        let gains = CrossfadeMath.gains(progress: progress)
        mpvEngine.volume = outputGain * gains.outgoing
        crossfadeEngine?.volume = outputGain * gains.incoming
        let step = CrossfadeMath.stepProgress(elapsed: elapsed, duration: active.duration)
        if crossfadeStepProgress != step {
            crossfadeStepProgress = step
        }
        if progress >= 1.0 {
            completeCrossfade()
        }
    }

    private func retireOutgoingEngine(_ retiring: MPVPlaybackEngine) {
        let completedRecord = retiring.streamRecordIsContiguous ? retiring.streamRecordURL : nil
        let reachedTime = retiring.currentTimeValue
        let recordedDuration = retiring.duration
        let recordHandler = retiring.onStreamRecordFinished
        if completedRecord != nil {
            retiring.streamRecordURL = nil
        }
        clearCallbacks(on: retiring)
        retiring.stop()
        if let completedRecord {
            recordHandler?(MPVPlaybackEngine.StreamRecordCompletion(
                url: completedRecord,
                reachedTime: reachedTime,
                streamDuration: recordedDuration
            ))
        }
        retiring.destroyAsync()
    }

    private func clearCallbacks(on engine: MPVPlaybackEngine) {
        engine.onTrackEnded = nil
        engine.onFailure = nil
        engine.onFailureCode = nil
        engine.onTimeUpdate = nil
        engine.onDurationUpdate = nil
        engine.onBufferingUpdate = nil
        engine.onFileLoaded = nil
        engine.onSeekableUpdate = nil
        engine.onStreamRecordFinished = nil
    }
}
