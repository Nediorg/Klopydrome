import AppKit
import NavidromeClient
import Observation
import SwiftUI

enum Motion {
    static let hover = Animation.snappy(duration: 0.12, extraBounce: 0)
    static let expand = Animation.snappy(duration: 0.2, extraBounce: 0)

    static var enabled: Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    static func spring(_ base: Animation) -> Animation {
        enabled ? base : .linear(duration: 0)
    }
}

@MainActor
@Observable
final class MotionPreferenceMonitor {
    static let shared = MotionPreferenceMonitor()

    private(set) var motionEnabled: Bool

    private init() {
        motionEnabled = Motion.enabled
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    private func refresh() {
        let updated = Motion.enabled
        if motionEnabled != updated {
            motionEnabled = updated
        }
    }
}

private struct HoverBrighten: ViewModifier {
    var amount: Double = 0.14
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .brightness(hovering ? amount : 0)
            .animation(Motion.spring(Motion.hover), value: hovering)
            .onHover { hovering = $0 }
    }
}

private struct HoverFill: ViewModifier {
    var fill: Color = Color.primary.opacity(0.1)
    var cornerRadius: CGFloat = 6
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill.opacity(hovering ? 1 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(Motion.spring(Motion.hover), value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverBrighten(amount: Double = 0.14) -> some View {
        modifier(HoverBrighten(amount: amount))
    }

    func scrollGatedHover(_ isHovered: Binding<Bool>, enabled: Bool = true) -> some View {
        onHover { inside in
            guard enabled else { return }
            let next = inside && !ScrollGate.shared.isScrolling
            if isHovered.wrappedValue != next {
                isHovered.wrappedValue = next
            }
        }
        .onDisappear {
            isHovered.wrappedValue = false
        }
    }

    func hoverFill(fill: Color = Color.primary.opacity(0.1), cornerRadius: CGFloat = 6) -> some View {
        modifier(HoverFill(fill: fill, cornerRadius: cornerRadius))
    }

    func emptyStatePinnedToTop(topPadding: CGFloat = 48) -> some View {
        self
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, topPadding)
    }
}

struct HorizontalShelf<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: spacing) {
                content()
            }
        }
        .scrollClipDisabled()
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct RatingStars: View {
    let song: SubsonicSong
    let app: AppState
    var size: CGFloat = 14
    var spacing: CGFloat = 3
    var onRate: ((Int) -> Void)?

    @State private var hoveredStar: Int?
    @State private var trackWidth: CGFloat = 0

    private var rating: Int { app.effectiveRating(for: song) }
    private var displayRating: Int { hoveredStar ?? rating }
    private var estimatedWidth: CGFloat { (size + spacing) * 5 }
    private var effectiveTrackWidth: CGFloat { trackWidth > 0 ? trackWidth : estimatedWidth }

    var body: some View {
        let content = HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    if let onRate {
                        onRate(star)
                    } else {
                        let target = star == rating ? 0 : star
                        app.setRating(target, for: song)
                    }
                } label: {
                    Image(systemName: star <= displayRating ? "star.fill" : "star")
                        .font(.system(size: size))
                        .foregroundStyle(star <= displayRating ? Color.yellow : Color.secondary)
                        .padding(.horizontal, spacing / 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.format("format.rating.rate", star))
                .accessibilityLabel(L10n.format("format.rating.rate", star))
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let slot = effectiveTrackWidth / 5
                let newStar = slot > 0 ? min(5, max(1, Int(point.x / slot) + 1)) : nil
                if newStar != hoveredStar { hoveredStar = newStar }
            case .ended:
                if hoveredStar != nil { hoveredStar = nil }
            @unknown default:
                break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rating".localized)
        .accessibilityValue(L10n.format("format.rating.outOfFive", rating))
        .contentShape(Rectangle())

        if size > 10 {
            content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                trackWidth = $0
            }
        } else {
            content
        }
    }
}

struct SongEllipsisMenu: View {
    let song: SubsonicSong
    var selection: [SubsonicSong] = []
    var resolveSelection: (() -> [SubsonicSong])?
    var resolvePlaylistIndices: (() -> [Int])?
    var foregroundStyle: Color = .secondary
    var app: AppState?
    var playlist: PlaylistSummary?
    var playlistIndex: Int?
    var extraActions: [SongMenuExtraAction] = []
    var compact: Bool = false
    var side: CGFloat?

    @Environment(AppState.self) private var envApp: AppState?
    @State private var isHovering = false

    private var resolvedApp: AppState? {
        app ?? envApp
    }

    private var resolvedSide: CGFloat {
        if let side { return side }
        return compact ? 24 : 28
    }

    var body: some View {
        ZStack {
            Image(systemName: "ellipsis")
                .font(.system(size: (resolvedSide <= 16) ? 10 : (compact ? 12 : 14), weight: .semibold))
                .foregroundStyle(foregroundStyle)
                .brightness(isHovering && !compact ? 0.14 : 0)

            EllipsisClickTrigger { event, view in
                guard let resolvedApp else { return }
                let targets: [SubsonicSong] = {
                    if let resolveSelection {
                        let resolved = resolveSelection()
                        return resolved.count > 1 ? resolved : [song]
                    }
                    return selection.isEmpty ? [song] : selection
                }()
                let resolvedIndices: [Int] = {
                    if targets.count > 1, let resolvePlaylistIndices {
                        let indices = resolvePlaylistIndices()
                        if !indices.isEmpty { return indices }
                    }
                    return playlistIndex.map { [$0] } ?? []
                }()
                let menu = buildSongActionMenu(
                    for: song,
                    app: resolvedApp,
                    selection: targets,
                    playlist: playlist,
                    playlistIndex: playlistIndex,
                    playlistIndices: resolvedIndices,
                    extraActions: extraActions
                )
                NSMenu.popUpContextMenu(menu, with: event, for: view)
            }
        }
        .frame(width: resolvedSide, height: resolvedSide)
        .contentShape(Rectangle())
        .help("More".localized)
        .accessibilityLabel("Song Actions".localized)
        .scrollGatedHover($isHovering, enabled: !compact)
    }
}

private struct EllipsisClickTrigger: NSViewRepresentable {
    var onMouseDown: (NSEvent, NSView) -> Void

    func makeNSView(context: Context) -> EllipsisClickNSView {
        let view = EllipsisClickNSView()
        view.onMouseDown = onMouseDown
        return view
    }

    func updateNSView(_ nsView: EllipsisClickNSView, context: Context) {
        nsView.onMouseDown = onMouseDown
    }
}

private final class EllipsisClickNSView: NSView {
    var onMouseDown: ((NSEvent, NSView) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?(event, self)
    }

    override func rightMouseDown(with event: NSEvent) {
        onMouseDown?(event, self)
    }
}

struct ActionPill: View {
    let title: String
    let systemImage: String
    let filled: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ActionPillLabel(title: title, systemImage: systemImage, filled: filled, hovering: hovering)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .accessibilityLabel(title.localized)
    }
}

private struct ActionPillLabel: View {
    let title: String
    let systemImage: String
    let filled: Bool
    var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage).font(AMFont.actionPillIcon)
            Text(title.localized).font(AMFont.actionPill)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Capsule().fill(fillColor))
        .overlay(Capsule().strokeBorder(filled ? Color.clear : Color.secondary.opacity(0.5)))
        .foregroundStyle(filled ? .white : Color.primary)
        .animation(Motion.spring(.snappy(duration: 0.15)), value: hovering)
    }

    private var fillColor: Color {
        if filled { return AMColor.accent }
        return hovering ? AMColor.surfaceLight : Color.clear
    }
}

private struct RoundSurfaceButton<Icon: View>: View {
    var size: CGFloat = 32
    let label: String
    let action: () -> Void
    @ViewBuilder let icon: (Bool) -> Icon

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(hovering ? AMColor.surfaceTertiaryHover : AMColor.surfaceLight)
                icon(hovering)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .onHover { hovering = $0 }
        }
        .buttonStyle(.plain)
        .frame(width: size, height: size)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct RoundFavoriteButton: View {
    let isStarred: Bool
    var size: CGFloat = 32
    let action: () -> Void

    var body: some View {
        RoundSurfaceButton(
            size: size,
            label: isStarred ? "Remove from Favorites".localized : "Add to Favorites".localized,
            action: action
        ) { _ in
            Image(systemName: isStarred ? "star.fill" : "star")
                .font(.system(size: 14))
                .foregroundStyle(isStarred ? AMColor.accent : Color.secondary)
        }
    }
}

struct RoundInfoButton: View {
    var title: String = "Artist Information".localized
    var size: CGFloat = 32
    let action: () -> Void

    var body: some View {
        RoundSurfaceButton(size: size, label: title, action: action) { hovering in
            Image(systemName: "info")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? Color.primary : Color.secondary)
        }
    }
}

public struct AdaptiveGridGeometry {
    public let cardWidth: CGFloat
    public let columns: [GridItem]
    public let columnCount: Int

    public init(availableWidth: CGFloat, minCard: CGFloat, gap: CGFloat) {
        let count = max(1, Int((availableWidth + gap) / (minCard + gap)))
        let rawWidth = (availableWidth - CGFloat(count - 1) * gap) / CGFloat(count)
        let width = floor(rawWidth)
        self.cardWidth = width
        self.columnCount = count
        self.columns = Array(repeating: GridItem(.fixed(width), spacing: gap), count: count)
    }
}

struct ExplicitBadge: View {
    var size: CGFloat = 11

    var body: some View {
        Image(systemName: "e.square.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(AMColor.secondaryText)
            .accessibilityLabel("Explicit".localized)
    }
}

