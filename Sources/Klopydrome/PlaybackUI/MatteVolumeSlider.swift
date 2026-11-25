import NavidromeClient
import SwiftUI

struct MatteVolumeSlider: View {
    @Binding var value: Float
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private let trackHeight: CGFloat = 6
    private let thumbDiameter: CGFloat = 18

    var body: some View {
        let increased = colorSchemeContrast == .increased
        GeometryReader { proxy in
            let width = proxy.size.width
            let progress = CGFloat(min(max(value, 0), 1))
            let thumbCenter = min(
                max(width * progress, thumbDiameter / 2),
                max(thumbDiameter / 2, width - thumbDiameter / 2)
            )

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.black.opacity(increased ? 0.5 : 0.34))
                    .overlay {
                        if increased {
                            Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1)
                        }
                    }
                    .frame(height: trackHeight)

                Capsule()
                    .fill(.white.opacity(increased ? 0.85 : 0.58))
                    .frame(width: width * progress, height: trackHeight)

                Circle()
                    .fill(.white.opacity(increased ? 0.98 : 0.78))
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
                    .offset(x: thumbCenter - thumbDiameter / 2)
            }
            .frame(width: width, height: thumbDiameter)
            .contentShape(Rectangle())
            .overlay {
                InteractiveSliderTrack(
                    onDragChanged: { progress in
                        value = Float(progress)
                    },
                    onScrollWheel: { delta in
                        let newVol = min(max(value + delta, 0), 1)
                        if abs(newVol - value) > 0.001 {
                            value = newVol
                        }
                    }
                )
            }
        }
        .frame(height: thumbDiameter)
        .volumeSliderAccessibility(value: $value)
    }
}

extension View {
    func volumeSliderAccessibility(value: Binding<Float>) -> some View {
        focusable()
            .onKeyPress(.leftArrow) {
                value.wrappedValue = max(0, value.wrappedValue - 0.05)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                value.wrappedValue = min(1, value.wrappedValue + 0.05)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Volume".localized)
            .accessibilityValue(Double(value.wrappedValue).formatted(.percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                let delta: Float = direction == .increment ? 0.05 : -0.05
                value.wrappedValue = min(max(value.wrappedValue + delta, 0), 1)
            }
    }
}
