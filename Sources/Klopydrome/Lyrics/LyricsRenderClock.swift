import Foundation

@MainActor
final class LyricsRenderClock {
    private var sampledTime: Double = 0
    private var sampledAt = Date()
    private var isPlaying = false
    private let maxExtrapolation: TimeInterval = 0.35

    var currentTime: Double {
        guard isPlaying else { return sampledTime }
        let elapsed = min(maxExtrapolation, Date().timeIntervalSince(sampledAt))
        return sampledTime + elapsed
    }

    var shouldAnimate: Bool {
        isPlaying && Date().timeIntervalSince(sampledAt) < maxExtrapolation
    }

    func synchronize(time: Double, isPlaying: Bool) {
        if self.isPlaying && !isPlaying && abs(time - sampledTime) <= maxExtrapolation {
            sampledTime = currentTime
        } else {
            sampledTime = time
        }
        sampledAt = Date()
        self.isPlaying = isPlaying
    }
}
