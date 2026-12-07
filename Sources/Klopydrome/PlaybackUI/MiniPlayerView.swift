import AppKit
import NavidromeClient
import SwiftUI

struct MiniPlayerView: View {
    @Environment(AppState.self) private var app

    @State private var isHovering = false
    @State private var controlsRemainVisible = false
    @State private var isLiveTimeActive = false
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var showingVolume = false

    private let updateWindowChrome: (Bool, AppState.PlayerPanelTab?) -> Void

    init(updateWindowChrome: @escaping (Bool, AppState.PlayerPanelTab?) -> Void) {
        self.updateWindowChrome = updateWindowChrome
    }

    private var activePanel: AppState.PlayerPanelTab? {
        app.visiblePlayerPanel
    }

    private var controlsVisible: Bool {
        isHovering || controlsRemainVisible
    }

    var body: some View {
        GeometryReader { proxy in
            let artworkSide = artworkSide(in: proxy.size)

            if let song = app.player.displaySong {
                artworkStage(song: song, side: artworkSide)
                    .frame(width: artworkSide, height: artworkSide)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                miniPlayerPlaceholder(side: artworkSide)
                    .overlay {
                        MiniPlayerWindowDragRegion()
                    }
                    .frame(width: artworkSide, height: artworkSide)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            updateWindowChrome(controlsVisible, activePanel)
        }
        .onHover(perform: updateHover)
        .onChange(of: app.visiblePlayerPanel) { _, _ in
            updateWindowChrome(controlsVisible, activePanel)
        }
        .onChange(of: app.serverConfig.theme) { _, newTheme in
            MiniPlayerPanelController.shared.syncAppearance(with: newTheme)
        }
        .preferredColorScheme(app.appearance)
        .onDisappear {
            hideControlsTask?.cancel()
        }
    }

    private func artworkSide(in size: CGSize) -> CGFloat {
        max(0, size.width)
    }

    private func artworkStage(song: SubsonicSong, side: CGFloat) -> some View {
        ZStack {
            miniPlayerPlaceholder(side: side)

            if let coverArt = song.coverArt, !coverArt.isEmpty {
                CoverArtView(
                    coverArt: coverArt,
                    size: side,
                    cornerRadius: 0,
                    shadow: false,
                    placeholderBackground: .clear
                )
                .transition(.opacity)
            }

            MiniPlayerWindowDragRegion()
                .frame(width: side, height: side)

            MiniPlayerControlsLayer(
                song: song,
                side: side,
                isVisible: controlsVisible || isLiveTimeActive,
                showingVolume: $showingVolume,
                togglePanel: togglePanel
            )
            .environment(\.colorScheme, .dark)
            .opacity(controlsVisible ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: controlsVisible)
            .allowsHitTesting(controlsVisible)
            .accessibilityHidden(!controlsVisible)
        }
    }

    private func miniPlayerPlaceholder(side: CGFloat) -> some View {
        ZStack {
            VisualEffectView(material: .underWindowBackground, blendingMode: .behindWindow)

            Image(systemName: "music.note")
                .font(.system(size: side * 0.38, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(width: side, height: side)
    }

    private func updateHover(_ hovering: Bool) {
        hideControlsTask?.cancel()

        guard !hovering else {
            isHovering = true
            controlsRemainVisible = true
            isLiveTimeActive = true
            updateWindowChrome(true, activePanel)
            return
        }

        isHovering = false

        hideControlsTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }

            while MiniPlayerPanelController.shared.isCursorInsidePanel
                || MiniPlayerPanelController.shared.isLiveResizing
                || NSEvent.pressedMouseButtons != 0 {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
            }
            showingVolume = false
            controlsRemainVisible = false
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            if !controlsVisible {
                isLiveTimeActive = false
                updateWindowChrome(false, activePanel)
            }
        }
    }

    private func togglePanel(_ panel: AppState.PlayerPanelTab) {
        app.togglePlayerPanel(panel)
    }
}

private struct MiniPlayerControlsLayer: View {
    private static let trackActionSide: CGFloat = 24

    @Environment(AppState.self) private var app

    let song: SubsonicSong
    let side: CGFloat
    let isVisible: Bool
    @Binding var showingVolume: Bool
    let togglePanel: (AppState.PlayerPanelTab) -> Void

    @State private var isHoveringStar = false
    @State private var isHoveringEllipsis = false

    var body: some View {
        ZStack {
            MiniPlayerBlurredArtworkView(coverArt: song.coverArt, size: side)

            VStack(spacing: 0) {
                header
                Spacer(minLength: 0)
            }

            trackDetails
                .padding(.horizontal, 28)
                .padding(.bottom, 14)
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: .bottomLeading
                )
        }
        .frame(width: side, height: side)
        .foregroundStyle(.white)
    }

    private var header: some View {
        HStack {
            Spacer(minLength: 84)
            MiniPlayerTopControls(
                showingVolume: $showingVolume,
                togglePanel: togglePanel
            )
        }
        .padding(.top, MiniPlayerLayout.topMenuEdgeInset)
        .padding(.trailing, MiniPlayerLayout.topMenuTrailingInset)
    }

    private var trackDetails: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.displayTitle)
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                    Text(song.displaySubtitle)
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.70))
                        .lineLimit(1)
                }
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .contentShape(Rectangle())
                .onTapGesture { showGoToMenu(for: song, app: app) }

                Spacer(minLength: 8)
                trackActions
            }
            .padding(.top, 3)

            if let error = app.player.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(2)
                    .padding(.top, 8)
            }

            VStack(spacing: 4) {
                MiniPlayerScrubber(
                    isVisible: isVisible,
                    trackOpacity: 0.18,
                    progressColor: .white,
                    progressOpacity: 0.62
                )
                MiniPlayerTimeRow(isVisible: isVisible)
            }
            .padding(.top, 12)

            MiniPlayerTransportControls()
                .padding(.top, 6)
        }
    }

    private var trackActions: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.15)) {
                    app.toggleStar(song)
                }
            } label: {
                Image(systemName: app.isStarred(song) ? "star.fill" : "star")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHoveringStar ? Color.black.opacity(0.85) : Color.white)
                    .frame(width: Self.trackActionSide, height: Self.trackActionSide)
                    .miniPlayerMatteCircle(fill: isHoveringStar ? .white.opacity(0.75) : .white.opacity(0.30))
                    .contentShape(Circle())
            }
            .buttonStyle(MiniPlayerActionButtonStyle())
            .onHover { isHoveringStar = $0 }
            .help(app.isStarred(song) ? "Remove from Favorites".localized : "Add to Favorites".localized)
            .accessibilityLabel(app.isStarred(song) ? "Remove from Favorites".localized : "Add to Favorites".localized)

            ZStack {
                Image(systemName: "ellipsis")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(isHoveringEllipsis ? Color.black.opacity(0.85) : Color.white)
                    .frame(width: Self.trackActionSide, height: Self.trackActionSide)
                    .miniPlayerMatteCircle(fill: isHoveringEllipsis ? .white.opacity(0.75) : .white.opacity(0.30))

                Menu {
                    SongActionItems(app: app, song: song, selection: [song])
                } label: {
                    Image(nsImage: EllipsisMenuIcon.transparentImage(size: Self.trackActionSide))
                        .frame(width: Self.trackActionSide, height: Self.trackActionSide)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: Self.trackActionSide, height: Self.trackActionSide)
            }
            .frame(width: Self.trackActionSide, height: Self.trackActionSide)
            .contentShape(Circle())
            .onHover { isHoveringEllipsis = $0 }
            .help("More".localized)
            .accessibilityLabel("Song Actions".localized)
        }
    }
}

private struct MiniPlayerWindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        MiniPlayerWindowDragView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class MiniPlayerWindowDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

extension View {
    func miniPlayerMatteCircle(fill: Color = .white.opacity(0.30)) -> some View {
        background(fill, in: Circle())
            .overlay {
                Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
    }
}

private struct MiniPlayerActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

private struct MiniPlayerScrubber: View {
    @Environment(AppState.self) private var app

    var isVisible: Bool = true
    var trackOpacity: Double = 0.15
    var progressColor: Color = AMColor.accent
    var progressOpacity: Double = 1

    @State private var dragProgress: CGFloat?
    @State private var frozenProgress: CGFloat = 0

    private let trackHeight: CGFloat = 6

    private var duration: Double { app.player.trackDuration }

    private var liveProgress: CGFloat {
        guard app.player.trackDuration > 0 else { return 0 }
        return CGFloat(min(max(app.player.currentTime / app.player.trackDuration, 0), 1))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .bottomLeading) {
                Capsule()
                    .fill(.white.opacity(trackOpacity))
                    .frame(height: trackHeight)
                MiniPlayerScrubberProgressOverlay(
                    width: width,
                    isVisible: isVisible,
                    dragProgress: dragProgress,
                    frozenProgress: frozenProgress,
                    progressFill: progressColor.opacity(progressOpacity)
                )
            }
            .frame(width: width, height: trackHeight)
            .clipped()
            .frame(height: 18, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(drag(width: width))
            .focusable()
            .onKeyPress(.leftArrow) {
                guard app.player.trackDuration > 0 else { return .ignored }
                app.player.skip(by: -Double(app.serverConfig.effectiveSeekStepSeconds))
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard app.player.trackDuration > 0 else { return .ignored }
                app.player.skip(by: Double(app.serverConfig.effectiveSeekStepSeconds))
                return .handled
            }
            .overlay {
                MiniPlayerScrubberAccessibilityOverlay(isVisible: isVisible)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 18)
        .onChange(of: isVisible) { _, visible in
            if !visible {
                frozenProgress = liveProgress
            }
        }
        .onDisappear {
            if dragProgress != nil {
                dragProgress = nil
                app.player.isScrubbing = false
            }
        }
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard app.player.trackDuration > 0, width > 0 else { return }
                let ratio = min(max(value.location.x / width, 0), 1)
                if dragProgress == nil {
                    app.player.beginScrub()
                }
                dragProgress = ratio
                app.player.scrub(to: ratio * duration)
            }
            .onEnded { _ in
                defer { dragProgress = nil }
                guard let dragProgress else { return }
                if app.player.trackDuration > 0 {
                    app.player.endScrub(at: dragProgress * duration)
                } else {
                    app.player.isScrubbing = false
                }
            }
    }
}

private struct MiniPlayerScrubberProgressOverlay: View {
    @Environment(AppState.self) private var app
    let width: CGFloat
    let isVisible: Bool
    let dragProgress: CGFloat?
    let frozenProgress: CGFloat
    let progressFill: Color

    private let trackHeight: CGFloat = 6

    private var trackProgress: CGFloat {
        if let dragProgress { return dragProgress }
        guard isVisible else { return frozenProgress }
        let duration = app.player.trackDuration
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(app.player.currentTime / duration, 0), 1))
    }

    var body: some View {
        Capsule()
            .fill(progressFill)
            .frame(width: max(width * trackProgress, trackHeight), height: trackHeight)
    }
}

private struct MiniPlayerScrubberAccessibilityOverlay: View {
    @Environment(AppState.self) private var app
    let isVisible: Bool
    @State private var voiceOverEnabled = NSWorkspace.shared.isVoiceOverEnabled

    var body: some View {
        Color.clear
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position".localized)
            .accessibilityValue(isVisible && voiceOverEnabled ? app.player.formattedCurrentTime() : "")
            .accessibilityAdjustableAction { direction in
                guard app.player.trackDuration > 0 else { return }
                let step = Double(app.serverConfig.effectiveSeekStepSeconds)
                app.player.skip(by: direction == .increment ? step : -step)
            }
            .onReceive(NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled)) { enabled in
                voiceOverEnabled = enabled
            }
    }
}
