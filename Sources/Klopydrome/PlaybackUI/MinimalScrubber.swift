import SwiftUI

struct MinimalScrubber: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let isLCDHovered: Bool
    var onHover: ((Bool) -> Void)?
    var onScrubbingChanged: ((Bool) -> Void)?
    var onTimeWidthsChanged: ((CGFloat, CGFloat) -> Void)?
    private var trackHeight: CGFloat { isLCDHovered ? 5 : 3 }
    private var hitHeight: CGFloat { isLCDHovered ? 18 : 12 }

    @State private var dragProgress: CGFloat?
    @State private var elapsedWidth: CGFloat = 0
    @State private var remainingWidth: CGFloat = 0

    private var isLoading: Bool {
        app.player.isBuffering || app.player.isLoading
    }

    private var trackDuration: Double { app.player.trackDuration }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .bottom) {
                Color.clear
                    .allowsHitTesting(false)
                content(width: width)
                    .allowsHitTesting(false)

                if isLCDHovered {
                    ScrubberTimeLabels(
                        trackHeight: trackHeight,
                        elapsedWidth: $elapsedWidth,
                        remainingWidth: $remainingWidth,
                        onTimeWidthsChanged: onTimeWidthsChanged
                    )
                }

                Color.clear
                    .frame(width: width, height: hitHeight)
                    .contentShape(Rectangle())
                    .overlay {
                        InteractiveSliderTrack(
                            onDragStarted: {
                                guard trackDuration > 0, width > 0 else { return }
                                onScrubbingChanged?(true)
                                if dragProgress == nil {
                                    app.player.beginScrub()
                                }
                            },
                            onDragChanged: { ratio in
                                guard trackDuration > 0, width > 0 else { return }
                                dragProgress = ratio
                                app.player.scrub(to: Double(ratio) * trackDuration)
                            },
                            onDragEnded: { ratio in
                                defer {
                                    dragProgress = nil
                                    onScrubbingChanged?(false)
                                }
                                guard trackDuration > 0, width > 0 else {
                                    app.player.isScrubbing = false
                                    return
                                }
                                app.player.endScrub(at: Double(ratio) * trackDuration)
                            },
                            onHoverChanged: { hovering in
                                onHover?(hovering)
                            },
                            calculateProgress: { point, size in
                                scrubberProgress(pointX: point.x, width: size.width)
                            }
                        )
                    }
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
                        ScrubberAccessibilityOverlay()
                            .allowsHitTesting(false)
                    }
            }
        }
    }

    private func content(width: CGFloat) -> some View {
        let increased = colorSchemeContrast == .increased
        return ZStack(alignment: .bottomLeading) {
            Rectangle()
                .fill(Color.primary.opacity(increased ? 0.30 : (isLCDHovered ? 0.20 : 0.13)))
                .frame(height: trackHeight)
                .overlay(alignment: .center) {
                    Rectangle()
                        .stroke(Color.primary.opacity(increased ? 0.45 : 0.18), lineWidth: 1)
                }

            if isLoading {
                SweepBar(width: width, trackHeight: trackHeight)
            }

            ScrubberProgressOverlay(
                width: width,
                trackHeight: trackHeight,
                isLCDHovered: isLCDHovered,
                increasedContrast: increased,
                dragProgress: dragProgress
            )
        }
        .frame(width: width, height: trackHeight)
        .clipped()
    }

    private func scrubberProgress(pointX: CGFloat, width: CGFloat) -> CGFloat {
        let deadzone: CGFloat = 5.0
        guard width > deadzone else { return 0 }
        if pointX <= deadzone { return 0 }
        let effectiveX = pointX - deadzone
        let effectiveWidth = width - deadzone
        return min(max(effectiveX / effectiveWidth, 0), 1)
    }
}

private struct ScrubberProgressOverlay: View {
    @Environment(AppState.self) private var app
    let width: CGFloat
    let trackHeight: CGFloat
    let isLCDHovered: Bool
    let increasedContrast: Bool
    let dragProgress: CGFloat?

    private var trackProgress: CGFloat {
        if let dragProgress { return dragProgress }
        let duration = app.player.trackDuration
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(app.player.currentTime / duration, 0), 1))
    }

    var body: some View {
        let progress = trackProgress
        ZStack(alignment: .bottomLeading) {
            Rectangle()
                .fill(Color.secondary.opacity(increasedContrast ? 0.95 : (isLCDHovered ? 0.85 : 0.65)))
                .frame(height: trackHeight)
                .scaleEffect(x: progress, anchor: .leading)

            Rectangle()
                .fill(Color.secondary.opacity(isLCDHovered ? 0.90 : 0.65))
                .overlay {
                    Rectangle()
                        .stroke(Color.primary.opacity(0.32), lineWidth: 1)
                }
                .frame(width: isLCDHovered ? 5 : 4, height: trackHeight + (isLCDHovered ? 6 : 4))
                .opacity(isLCDHovered ? 1 : 0)
                .offset(x: progress * width - (isLCDHovered ? 2.5 : 2))
        }
    }
}

private struct ScrubberTimeLabels: View {
    @Environment(AppState.self) private var app
    let trackHeight: CGFloat
    @Binding var elapsedWidth: CGFloat
    @Binding var remainingWidth: CGFloat
    let onTimeWidthsChanged: ((CGFloat, CGFloat) -> Void)?

    var body: some View {
        HStack {
            Text(app.player.formattedCurrentTime())
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
                    elapsedWidth = newWidth
                    onTimeWidthsChanged?(newWidth, remainingWidth)
                }
            Spacer(minLength: 0)
            Text(app.player.formattedRemainingTime())
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
                    remainingWidth = newWidth
                    onTimeWidthsChanged?(elapsedWidth, newWidth)
                }
        }
        .font(.system(size: 8, weight: .medium, design: .monospaced))
        .foregroundStyle(AMColor.secondaryText)
        .padding(.leading, PlayerLCDMetrics.timeHorizontalPadding)
        .padding(.trailing, max(0, PlayerLCDMetrics.timeHorizontalPadding - 2))
        .padding(.bottom, trackHeight)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

private struct ScrubberAccessibilityOverlay: View {
    @Environment(AppState.self) private var app
    @State private var voiceOverEnabled = NSWorkspace.shared.isVoiceOverEnabled

    var body: some View {
        Color.clear
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position".localized)
            .accessibilityValue(voiceOverEnabled ? app.player.formattedCurrentTime() : "")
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

private struct SweepBar: View {
    let width: CGFloat
    let trackHeight: CGFloat
    private let motionMonitor = MotionPreferenceMonitor.shared

    private let cycleSeconds: Double = 1.3

    var body: some View {
        let motionEnabled = motionMonitor.motionEnabled
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !motionEnabled)) { context in
            let offsetFraction: CGFloat = {
                guard motionEnabled else { return 0.25 }
                let t = context.date.timeIntervalSinceReferenceDate
                let phase = t.truncatingRemainder(dividingBy: cycleSeconds) / cycleSeconds
                return -0.5 + CGFloat(phase) * 1.65
            }()

            Rectangle()
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: AMColor.accent.opacity(0), location: 0),
                            .init(color: AMColor.accent.opacity(0.9), location: 0.5),
                            .init(color: AMColor.accent.opacity(0), location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: max(16, width * 0.45), height: trackHeight)
                .offset(x: offsetFraction * width)
        }
    }
}
