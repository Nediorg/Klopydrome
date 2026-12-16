import Foundation
import NavidromeClient

extension Player {
    func configureNextTrackPreloading(enabled: Bool) {
        nextTrackPreloadingEnabled = enabled
        if !enabled { resetPreloadedNext() }
    }

    func evaluateNextTrackPreload(at seconds: Double) {
        guard nextTrackPreloadingEnabled,
              engineKind == .mpv, isPlaying, !isScrubbing,
              let song = nextSongForPreloading,
              !shouldCrossfade(to: song) else {
            return
        }
        if preloadedNextSongID != song.id || !mpvEngine.hasAppendedTrack {
            preloadNextMPVTrack(song)
        }
    }

    func resetPreloadedNext() {
        mpvEngine.clearAppended()
        preloadedNextSong = nil
        preloadedNextSongID = nil
        preloadedSourceURL = nil
    }

    var nextQueueIndexForPreloading: Int? {
        guard queue.count > 1, queue.indices.contains(currentIndex),
              repeatMode != .one else { return nil }
        if currentIndex + 1 < queue.count { return currentIndex + 1 }
        return repeatMode == .all ? queue.startIndex : nil
    }

    var nextSongForPreloading: SubsonicSong? {
        guard let index = nextQueueIndexForPreloading else { return nil }
        return queue[index]
    }

    var hasLoadedPreloadForNextTrack: Bool {
        guard engineKind == .mpv,
              repeatMode != .one,
              let next = nextSongForPreloading,
              preloadedNextSongID == next.id else {
            return false
        }
        return mpvEngine.hasAppendedTrack || mpvEngine.didAdvanceToAppendedTrack
    }

    func promotePreloadedMPVTrack(for song: SubsonicSong, autoPlay: Bool, recordHistory: Bool = true) -> Bool {
        guard engineKind == .mpv,
              preloadedNextSongID == song.id,
              mpvEngine.hasAppendedTrack || mpvEngine.didAdvanceToAppendedTrack else {
            return false
        }
        if mpvEngine.didAdvanceToAppendedTrack {
            mpvEngine.pruneFinishedHead()
        } else if mpvEngine.hasAppendedTrack {
            guard mpvEngine.skipToAppendedTrack(autoPlay: autoPlay) else {
                resetPreloadedNext()
                return false
            }
        }
        applyPromotedTrackState(for: song, autoPlay: autoPlay, recordHistory: recordHistory)
        if nextTrackPreloadingEnabled, let next = nextSongForPreloading {
            preloadNextMPVTrack(next)
        }
        onTrackPromoted?(song)
        return true
    }

    private func applyPromotedTrackState(for song: SubsonicSong, autoPlay: Bool, recordHistory: Bool) {
        resetRemoteStreamRecovery()
        crossfadeFailedSongID = nil
        currentSourceURL = preloadedSourceURL
        preloadedSourceURL = nil
        preloadedNextSong = nil
        preloadedNextSongID = nil
        mpvLoadGeneration += 1
        mpvStreamOffset = 0
        resetSeekState()
        isLoading = !mpvEngine.isLoaded
        isPlaying = autoPlay
        isBuffering = autoPlay ? mpvEngine.isBuffering : false
        currentTime = 0
        duration = 0
        syncDurationFromMPVEngine()
        lastError = nil
        hasReportedFailure = false
        if autoPlay && (isLoading || isBuffering) {
            scheduleBufferingWatchdogIfNeeded()
        }
        if recordHistory {
            appendHistory(song)
        }
        updateNowPlayingInfo()
    }

    func preloadNextMPVTrack(_ song: SubsonicSong) {
        guard !shouldCrossfade(to: song),
              preloadedNextSongID != song.id || !mpvEngine.hasAppendedTrack,
              let url = onNextTrackPreloadRequest?(song) else {
            return
        }
        resetPreloadedNext()
        preloadedNextSong = song
        preloadedNextSongID = song.id
        preloadedSourceURL = url
        if let coverArt = song.coverArt, !coverArt.isEmpty {
            Task {
                _ = await CoverArtStore.shared.image(coverArt: coverArt, size: 240)
            }
        }
        mpvEngine.append(
            url: url,
            replayGain: song.replayGain,
            httpCookieHeader: cookieHeaderProvider?(url)
        )
    }

    func syncPreloadedNextWithQueue() {
        let next = nextSongForPreloading
        let nextID = next?.id
        if isCrossfading {
            if activeCrossfade?.successorID != nextID {
                cancelCrossfade()
            }
            return
        }
        if crossfadeNextSongID != nil && crossfadeNextSongID != nextID {
            resetCrossfadePreload()
        }
        if crossfadeFailedSongID != nil && crossfadeFailedSongID != nextID {
            crossfadeFailedSongID = nil
        }
        guard engineKind == .mpv, nextTrackPreloadingEnabled else { return }
        if let next, shouldCrossfade(to: next) {
            resetPreloadedNext()
            return
        }
        if preloadedNextSongID != nextID {
            resetPreloadedNext()
            if isPlaying, !isScrubbing, let next {
                preloadNextMPVTrack(next)
            }
        }
    }
}
