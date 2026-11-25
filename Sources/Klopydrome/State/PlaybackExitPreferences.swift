import Foundation

struct PlaybackExitPreferences: Equatable {
    static let volumeKey = "playbackExitVolume"
    static let shuffleEnabledKey = "playbackExitShuffleEnabled"

    var volume: Float
    var shuffleEnabled: Bool

    init(volume: Float = 1, shuffleEnabled: Bool = false) {
        self.volume = Self.normalized(volume)
        self.shuffleEnabled = shuffleEnabled
    }

    static func load(from defaults: UserDefaults = .standard) -> PlaybackExitPreferences {
        let savedVolume = (defaults.object(forKey: volumeKey) as? NSNumber)?.floatValue ?? 1
        let shuffleEnabled = defaults.object(forKey: shuffleEnabledKey) as? Bool ?? false
        return PlaybackExitPreferences(volume: savedVolume, shuffleEnabled: shuffleEnabled)
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(volume, forKey: Self.volumeKey)
        defaults.set(shuffleEnabled, forKey: Self.shuffleEnabledKey)
    }

    private static func normalized(_ volume: Float) -> Float {
        guard volume.isFinite else { return 1 }
        return min(1, max(0, volume))
    }
}

extension AppState {
    func restorePlaybackExitPreferences() {
        let preferences = PlaybackExitPreferences.load()
        player.volume = preferences.volume
        player.setShuffleEnabled(preferences.shuffleEnabled)
    }

    func savePlaybackExitPreferences() {
        PlaybackExitPreferences(
            volume: player.volume,
            shuffleEnabled: player.shufflePreferenceEnabled
        ).save()
    }
}
