import SwiftUI
import NavidromeClient

struct LyricsView: View {
    private struct RenderState {
        let activeIndex: Int?
        let scrollDirection: Int
        let playing: Bool
        let motion: LyricsAnimationMotion
        let blurEnabled: Bool
        let wrapWidth: CGFloat
    }

    private final class LineFramesBox {
        var frames: [Int: CGRect] = [:]
    }

    @Environment(AppState.self) var app
    @State private var autoScrollEnabled = true
    @State private var isUserScrolling = false
    private var isBrowsing: Bool { !autoScrollEnabled || isUserScrolling }
    @State private var isInitiallyPositioned = false
    @State private var lineFramesBox = LineFramesBox()
    @State private var scrollCoordinator: LyricsScrollAnimator.Coordinator?
    @State private var lyricRenderClock = LyricsRenderClock()
    @State private var clockActiveIndex: Int?
    @State private var scrollDirection: Int = 1
    @State private var seekGuardIndex: Int?
    @State private var seekGuardUntil = Date.distantPast
    @State private var clockSyncGeneration = 0
    private let lyricSpacing: CGFloat = 4
    private let lyricHorizontalPadding: CGFloat = 40

    static let followDuration: TimeInterval = 0.4
    private static let lyricsScrollSpace = "lyricsScrollSpace"
    private static let lineLead: Double = 0.115
    private static let richLineLead: Double = 0.150
    var body: some View {
        Group {
            if app.lyrics.isLoading && app.lyrics.syncedLines.isEmpty && app.lyrics.plainText == nil {
                ProgressView("Loading lyrics…".localized)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !app.lyrics.syncedLines.isEmpty {
                syncedLyrics
            } else if let text = app.lyrics.plainText, !text.isEmpty {
                ScrollView {
                    Text(text)
                        .font(.system(.title3, design: .default))
                        .lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(24)
                }
            } else {
                Text("Lyrics not found.".localized)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            refreshClockAndIndex(restartScheduler: true)
        }
        .task(id: app.player.displaySong?.id) {
            guard let song = app.player.displaySong else {
                app.lyrics.reset()
                return
            }
            await app.lyrics.load(song: song, client: app.client, cache: app.cache)
        }
        .background {
            LyricsClockSynchronizer { restartScheduler in
                refreshClockAndIndex(restartScheduler: restartScheduler)
            }
        }
        .onChange(of: app.lyrics.loadedForSongID) { _, _ in
            autoScrollEnabled = true
            isInitiallyPositioned = false
            lineFramesBox.frames.removeAll()
            scrollCoordinator = nil
            refreshClockAndIndex(restartScheduler: true)
        }
        .onChange(of: app.lyrics.syncedLines.count) { _, count in
            guard count > 0 else { return }
            refreshClockAndIndex(restartScheduler: true)
            positionInitiallyIfNeeded()
        }
    }

    private var effectivePlaybackTime: Double {
        app.player.currentTime
            + app.serverConfig.effectiveLyricsDefaultOffset
            + leadSeconds
    }

    private var syncedLyrics: some View {
        let playing = app.player.isPlaying && !app.player.isBuffering && !app.player.isLoading
        let motion = app.serverConfig.effectiveLyricsAnimationMotion
        let blurEnabled = app.serverConfig.effectiveLyricsBlurEnabled
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
        return GeometryReader { geo in
            let renderState = RenderState(
                activeIndex: clockActiveIndex,
                scrollDirection: scrollDirection,
                playing: playing,
                motion: motion,
                blurEnabled: blurEnabled,
                wrapWidth: Self.lineWrapWidth(
                    viewportWidth: geo.size.width,
                    horizontalPadding: lyricHorizontalPadding
                )
            )
            ScrollView {
                VStack(spacing: lyricSpacing) {
                    Color.clear
                        .frame(height: Self.edgeInset(for: geo.size.height))
                        .accessibilityHidden(true)

                    ForEach(app.lyrics.syncedLines.indices, id: \.self) { index in
                        staggeredLyricLine(
                            line: app.lyrics.syncedLines[index],
                            index: index,
                            displayInfo: app.lyrics.cachedLineDisplayInfo(for: index),
                            renderState: renderState
                        )
                        .background(GeometryReader { lineGeo in
                            Color.clear.preference(
                                key: LyricsLineFrameKey.self,
                                value: [index: lineGeo.frame(in: .named(Self.lyricsScrollSpace))]
                            )
                        })
                    }

                    Color.clear
                        .frame(height: Self.edgeInset(for: geo.size.height))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, lyricHorizontalPadding)
                .coordinateSpace(name: Self.lyricsScrollSpace)
                .onPreferenceChange(LyricsLineFrameKey.self) { newFrames in
                    lineFramesBox.frames = newFrames
                    scrollCoordinator?.lineFrames = newFrames
                    let wasInitiallyPositioned = isInitiallyPositioned
                    positionInitiallyIfNeeded()
                    if wasInitiallyPositioned {
                        recenterActiveLineIfNeeded(onlyWhenIdle: true)
                    }
                }
                .background(alignment: .top) {
                    LyricsScrollAnimator(
                        coordinator: $scrollCoordinator,
                        onUserScrollChange: { isScrolling in
                            isUserScrolling = isScrolling
                            if isScrolling && autoScrollEnabled {
                                autoScrollEnabled = false
                            }
                        },
                        onAttach: {
                            positionInitiallyIfNeeded()
                        },
                        onViewportSizeChange: {
                            recenterActiveLineIfNeeded(onlyWhenIdle: false)
                        }
                    )
                    .frame(width: 0, height: 0)
                }
            }
            .opacity(isInitiallyPositioned ? 1 : 0)
            .scrollIndicators(.hidden)
            .onAppear {
                refreshClockAndIndex(restartScheduler: true)
                positionInitiallyIfNeeded()
            }
            .onDisappear {
                lineFramesBox.frames.removeAll()
                scrollCoordinator = nil
                isInitiallyPositioned = false
            }
            .task(id: boundaryTaskKey) {
                await runLineBoundaryScheduler()
            }
            .overlay(alignment: .bottom) {
                ZStack {
                    if !autoScrollEnabled {
                        Button(action: resumeFollowing) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.down.to.line")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("To Current Line".localized)
                                    .font(AMFont.miniTitle)
                            }
                            .foregroundStyle(AMColor.primaryText)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(AMColor.primaryText.opacity(0.18), lineWidth: 0.5)
                            }
                            .shadow(color: .black.opacity(0.20), radius: 8, y: 3)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Capsule())
                        .padding(.bottom, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.88), value: autoScrollEnabled)
            }

            .onChange(of: clockActiveIndex, initial: true) { oldIndex, newIndex in
                if let old = oldIndex, let new = newIndex, new != old {
                    scrollDirection = new >= old ? 1 : -1
                }
                guard isInitiallyPositioned, autoScrollEnabled, let index = newIndex else { return }
                follow(to: index)
            }
            .onChange(of: scrollCoordinator) { _, coord in
                guard let coord else { return }
                coord.lineFrames = lineFramesBox.frames
                positionInitiallyIfNeeded()
            }
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.06),
                    .init(color: .black, location: 0.94),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}

// MARK: - Subviews & Scrolling

extension LyricsView {
    @ViewBuilder
    private func staggeredLyricLine(
        line: SyncedLine,
        index: Int,
        displayInfo: LyricsStore.LineDisplayInfo,
        renderState: RenderState
    ) -> some View {
        let text = line.value ?? ""
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if hasFollowingLyric(after: index) {
                LyricsPauseMarker(
                    progress: 0,
                    renderClock: lyricRenderClock,
                    pauseRange: pauseRange(at: index),
                    index: index,
                    activeLineIndex: renderState.activeIndex,
                    scrollDirection: renderState.scrollDirection,
                    lineDistance: index - (renderState.activeIndex ?? index),
                    isBrowsing: isBrowsing,
                    isPlaying: renderState.playing,
                    motion: renderState.motion,
                    blurEnabled: renderState.blurEnabled,
                    countdownEnabled: true
                ) { seekToLine(index) }
                .equatable()
                .id(index)
            } else {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .id(index)
            }
        } else {
            karaokeLineRow(
                line: line,
                index: index,
                displayInfo: displayInfo,
                renderState: renderState
            )
        }
    }

    private func karaokeLineRow(
        line: SyncedLine,
        index: Int,
        displayInfo: LyricsStore.LineDisplayInfo,
        renderState: RenderState
    ) -> some View {
        let lineStart = line.start.map { $0 / 1000 }
        return KaraokeLine(
            text: line.value ?? "",
            lineStart: lineStart,
            currentTime: lineStart ?? 0,
            renderClock: lyricRenderClock,
            state: lyricState(index: index, activeIndex: renderState.activeIndex),
            index: index,
            activeLineIndex: renderState.activeIndex,
            scrollDirection: renderState.scrollDirection,
            words: displayInfo.words,
            precomputedReserveText: displayInfo.reserveText,
            precomputedWordSync: displayInfo.wordSync,
            maxLayoutWidth: renderState.wrapWidth,
            fillLive: renderState.activeIndex == index && renderState.playing,
            isBrowsing: isBrowsing,
            fontSize: app.serverConfig.effectiveLyricsFontSize,
            motion: renderState.motion,
            blurEnabled: renderState.blurEnabled
        ) { seekToLine(index) }
        .equatable()
        .id(index)
    }

    private func follow(to index: Int, animated: Bool = true) {
        guard let animator = scrollCoordinator,
              let scrollView = animator.scrollView,
              let frame = animator.lineFrames[index] ?? lineFramesBox.frames[index] else { return }
        if animator.lineFrames.isEmpty && !lineFramesBox.frames.isEmpty {
            animator.lineFrames = lineFramesBox.frames
        }
        let viewport = scrollView.contentView.bounds.height
        guard viewport > 0 else { return }
        let anchorY = viewport * 0.50
        let offset = max(0, frame.midY - anchorY)
        if animated {
            animator.animate(to: offset, duration: Self.followDuration)
        } else {
            animator.jump(to: offset)
        }
    }

    private func positionInitiallyIfNeeded() {
        guard !isInitiallyPositioned,
              let animator = scrollCoordinator,
              let scrollView = animator.scrollView,
              scrollView.contentView.bounds.height > 0,
              (scrollView.documentView?.frame.height ?? 0) > 0,
              !lineFramesBox.frames.isEmpty else { return }
        if let index = clockActiveIndex {
            follow(to: index, animated: false)
        }
        withAnimation(.easeOut(duration: 0.16)) {
            isInitiallyPositioned = true
        }
    }

    private func resumeFollowing() {
        autoScrollEnabled = true
        guard let index = clockActiveIndex else { return }
        follow(to: index)
    }

    private func recenterActiveLineIfNeeded(onlyWhenIdle: Bool) {
        guard isInitiallyPositioned,
              autoScrollEnabled,
              !isUserScrolling,
              let index = clockActiveIndex,
              let animator = scrollCoordinator else { return }
        if onlyWhenIdle && animator.isAnimating {
            return
        }
        follow(to: index, animated: false)
    }

    private var boundaryTaskKey: String {
        let playing = app.player.isPlaying && !app.player.isBuffering && !app.player.isLoading
        return "\(app.lyrics.loadedForSongID ?? "")|\(playing)|\(clockSyncGeneration)"
    }

    private func runLineBoundaryScheduler() async {
        while !Task.isCancelled {
            guard app.player.isPlaying, !app.player.isBuffering, !app.player.isLoading else { return }
            let now = Date.now
            if let guardIndex = seekGuardIndex {
                if now < seekGuardUntil {
                    if clockActiveIndex != guardIndex { clockActiveIndex = guardIndex }
                    let wait = max(0.015, seekGuardUntil.timeIntervalSince(now))
                    try? await Task.sleep(for: .seconds(min(wait, 0.25)))
                    continue
                }
                seekGuardIndex = nil
            }
            let time = lyricRenderClock.currentTime
            let index = app.lyrics.activeLineIndex(at: time)
            if index != clockActiveIndex {
                clockActiveIndex = index
            }
            guard let nextStart = app.lyrics.nextLineStart(after: time) else { return }
            let delay = max(0.015, min(nextStart - time, 0.35))
            try? await Task.sleep(for: .seconds(delay))
        }
    }

    static func seekTargetTime(lineStartMs: Double, offset: Double) -> Double {
        max(0, lineStartMs / 1000 - offset)
    }

    private func seekToLine(_ index: Int) {
        guard index >= 0, index < app.lyrics.syncedLines.count,
              let startMs = app.lyrics.syncedLines[index].start else { return }
        if let current = clockActiveIndex, index != current {
            scrollDirection = index >= current ? 1 : -1
        }
        let target = Self.seekTargetTime(
            lineStartMs: startMs,
            offset: app.serverConfig.effectiveLyricsDefaultOffset
        )
        app.player.endScrub(at: target)
        synchronizeRenderClock()
        let alreadyActive = clockActiveIndex == index
        seekGuardIndex = index
        seekGuardUntil = Date.now.addingTimeInterval(1)
        clockActiveIndex = index
        clockSyncGeneration &+= 1
        autoScrollEnabled = true
        if alreadyActive {
            follow(to: index)
        }
    }

    private static func edgeInset(for viewportHeight: CGFloat) -> CGFloat {
        max(0, viewportHeight * 0.50)
    }

    static func lineWrapWidth(viewportWidth: CGFloat, horizontalPadding: CGFloat) -> CGFloat {
        max(0, (viewportWidth - horizontalPadding * 2) / KaraokeLine.maxLineScale)
    }

    func lyricState(index: Int, activeIndex: Int?) -> LyricLineState {
        guard let active = activeIndex else { return .future }
        if index < active { return .past }
        if index == active { return .now }
        return .future
    }

    private var leadSeconds: Double {
        if !app.lyrics.wordsByLine.isEmpty || app.lyrics.hasInlineMarkers {
            return Self.richLineLead
        }
        return Self.lineLead
    }

    private func synchronizeRenderClock() {
        let playing = app.player.isPlaying && !app.player.isBuffering && !app.player.isLoading
        lyricRenderClock.synchronize(
            time: effectivePlaybackTime,
            isPlaying: playing
        )
    }

    private func refreshClockAndIndex(restartScheduler: Bool = false) {
        synchronizeRenderClock()
        if restartScheduler {
            clockSyncGeneration &+= 1
        }
        let time = lyricRenderClock.currentTime
        guard !app.player.isBuffering, !app.player.isLoading else {
            return
        }
        let index = app.lyrics.activeLineIndex(at: time)
        if let guardIndex = seekGuardIndex {
            if Date.now < seekGuardUntil, app.player.isSeekInFlight || index != guardIndex {
                return
            }
            seekGuardIndex = nil
        }
        if index != clockActiveIndex {
            clockActiveIndex = index
        }
    }
}
