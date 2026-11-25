import SwiftUI
import NavidromeClient

struct TransportControls: View {
    @Environment(AppState.self) private var app
    @State private var shuffleHover = false
    @State private var repeatHover = false

    private var repeatIcon: String {
        switch app.player.repeatMode {
        case .one: return "repeat.1"
        default: return "repeat"
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Button {
                app.player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 13))
                    .foregroundStyle(
                        shuffleHover && !app.player.shuffle
                            ? Color.primary.opacity(0.9)
                            : (app.player.shuffle ? AMColor.accent : Color.secondary)
                    )
                    .brightness(shuffleHover && app.player.shuffle ? 0.22 : 0)
                    .frame(minWidth: 30, minHeight: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!app.player.hasQueue)
            .onHover { shuffleHover = $0 }
            .accessibilityLabel("Shuffle".localized)
            .help("Shuffle".localized)

            sideButton("backward.fill", help: "Previous Track".localized) {
                app.player.previous()
            }

            Button {
                app.player.togglePlayPause()
            } label: {
                Image(systemName: app.player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 23))
                    .contentTransition(.symbolEffect(.replace, options: .speed(1.8)))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!app.player.hasQueue)
            .hoverFill(fill: Color.primary.opacity(0.12))
            .foregroundStyle(Color.primary)
            .animation(.snappy(duration: 0.14, extraBounce: 0), value: app.player.isPlaying)
            .help("Play/Pause".localized)
            .accessibilityLabel((app.player.isPlaying ? "Pause" : "Play").localized)

            sideButton("forward.fill", help: "Next Track".localized) {
                app.player.next()
            }

            Button {
                app.player.cycleRepeat()
            } label: {
                Image(systemName: repeatIcon)
                    .font(.system(size: 13))
                    .foregroundStyle(
                        repeatHover && app.player.repeatMode == .off
                            ? Color.primary.opacity(0.9)
                            : (app.player.repeatMode != .off ? AMColor.accent : Color.secondary)
                    )
                    .brightness(repeatHover && app.player.repeatMode != .off ? 0.22 : 0)
                    .frame(minWidth: 30, minHeight: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!app.player.hasQueue)
            .onHover { repeatHover = $0 }
            .accessibilityLabel("Repeat".localized)
            .help("Repeat".localized)
        }
    }

    private func sideButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(Color.secondary)
                .frame(minWidth: 30, minHeight: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!app.player.hasQueue)
        .accessibilityLabel(help)
        .help(help)
        .frame(width: 30, height: 24)
        .hoverFill()
    }
}
