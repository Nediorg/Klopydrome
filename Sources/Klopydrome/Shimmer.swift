import AppKit
import NavidromeClient
import Observation
import SwiftUI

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

struct Shimmer: ViewModifier {
    let enabled: Bool
    @State private var phase: CGFloat = -1

    private var shouldAnimate: Bool {
        enabled && MotionPreferenceMonitor.shared.motionEnabled
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if shouldAnimate {
                    ShimmerBand(phase: phase)
                        .allowsHitTesting(false)
                }
            }
            .clipped()
            .onAppear {
                updateAnimation(active: shouldAnimate)
            }
            .onDisappear {
                phase = -1
            }
            .onChange(of: shouldAnimate) { _, active in
                updateAnimation(active: active)
            }
    }

    private func updateAnimation(active: Bool) {
        if active {
            phase = -1
            withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                phase = 1
            }
        } else {
            withAnimation(.linear(duration: 0)) {
                phase = -1
            }
        }
    }
}

struct ShimmerBand: View {
    let phase: CGFloat
    var body: some View {
        GeometryReader { geo in
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0), location: 0),
                    .init(color: .white.opacity(0.16), location: 0.35),
                    .init(color: .white.opacity(0.16), location: 0.65),
                    .init(color: .white.opacity(0), location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .rotationEffect(.degrees(18))
            .scaleEffect(x: 0.85, y: 1.6)
            .offset(x: phase * geo.size.width * 2.2)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    func shimmering(_ enabled: Bool = true) -> some View {
        modifier(Shimmer(enabled: enabled))
    }
}
