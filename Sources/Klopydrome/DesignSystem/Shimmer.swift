import SwiftUI

private struct Shimmer: ViewModifier {
    let enabled: Bool

    private var shouldAnimate: Bool {
        enabled && MotionPreferenceMonitor.shared.motionEnabled
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if shouldAnimate {
                    ShimmerBand()
                        .allowsHitTesting(false)
                }
            }
            .clipped()
    }
}

private struct ShimmerBand: View {
    private static let cycleDuration: Double = 1.8
    private static let sweepDuration: Double = 1.35
    private static let cosAngle: CGFloat = 0.93969262
    private static let sinAngle: CGFloat = 0.34202014

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let peakOpacity = colorScheme == .dark ? 0.12 : 0.50
        let gradient = Self.shimmerGradient(peakOpacity: peakOpacity)
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: Self.cycleDuration)
            Canvas { graphics, size in
                guard size.width > 0, size.height > 0, elapsed < Self.sweepDuration else { return }
                let raw = elapsed / Self.sweepDuration
                let smooth = raw * raw * (3 - 2 * raw)
                let progress = CGFloat(0.35 * raw + 0.65 * smooth)
                let bandWidth = min(max(size.width * 0.45, 120), 280)
                let halfBand = bandWidth * 0.5
                let maxProjection = size.width * Self.cosAngle + size.height * Self.sinAngle
                let center = -halfBand + progress * (maxProjection + bandWidth)
                let start = CGPoint(
                    x: (center - halfBand) * Self.cosAngle,
                    y: (center - halfBand) * Self.sinAngle
                )
                let end = CGPoint(
                    x: (center + halfBand) * Self.cosAngle,
                    y: (center + halfBand) * Self.sinAngle
                )
                graphics.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .linearGradient(gradient, startPoint: start, endPoint: end)
                )
            }
        }
        .allowsHitTesting(false)
    }

    private static func shimmerGradient(peakOpacity: Double) -> Gradient {
        Gradient(stops: [
            .init(color: .white.opacity(0), location: 0.00),
            .init(color: .white.opacity(peakOpacity * 0.12), location: 0.22),
            .init(color: .white.opacity(peakOpacity * 0.55), location: 0.38),
            .init(color: .white.opacity(peakOpacity), location: 0.50),
            .init(color: .white.opacity(peakOpacity * 0.55), location: 0.62),
            .init(color: .white.opacity(peakOpacity * 0.12), location: 0.78),
            .init(color: .white.opacity(0), location: 1.00)
        ])
    }
}

extension View {
    func shimmering(_ enabled: Bool = true) -> some View {
        modifier(Shimmer(enabled: enabled))
    }
}
