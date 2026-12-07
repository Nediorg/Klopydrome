import Foundation
import NavidromeClient

struct ServerConfig: Codable, Equatable {
    var url: String
    var username: String
    var authMode: AuthMode
    var cacheEnabled: Bool
    var maxBitRate: Int
    var serverName: String
    var format: String? = nil
    var streamCacheLimitBytes: Int? = nil
    var totalCacheLimitBytes: Int? = nil
    var theme: AppTheme? = nil
    var coverResolution: CoverResolution? = nil
    var playbackEngine: PlaybackEngine? = nil
    var automixEnabled: Bool? = nil
    var automixFadeDuration: Double? = nil
    var automixApplyToAlbums: Bool? = nil
    var automixReplayGainEnabled: Bool? = nil
    var replayGainMode: ReplayGainMode? = nil
    var replayGainPreampDB: Float? = nil
    var silenceTrimMode: SilenceTrimMode? = nil
    var nextTrackPreloadingEnabled: Bool? = nil
    var discordRichPresenceEnabled: Bool? = nil
    var discordApplicationID: String? = nil
    var discordShowPaused: Bool? = nil
    var lyricsFontSize: LyricsFontSize? = nil
    var lyricsAnimationMotion: LyricsAnimationMotion? = nil
    var lyricsBlurEnabled: Bool? = nil
    var lyricsDefaultOffset: Double? = nil
    var autoReconnectEnabled: Bool? = nil
    var forceOfflineMode: Bool? = nil
    var downloadTranscoded: Bool? = nil
    var cacheStarredSongs: Bool? = nil
    var cacheStarredAlbums: Bool? = nil
    var cacheStarredArtists: Bool? = nil
    var cachePlaylists: Bool? = nil
    var suppressOfflinePrompts: Bool? = nil
    var suppressOfflineActionWarning: Bool? = nil
    var suppressPendingMutations: Bool? = nil
    var suppressServerScanWarning: Bool? = nil
    var adaptiveCellularDataEnabled: Bool? = nil
    var allowInsecureHTTP: Bool? = nil
    var trackNotificationsEnabled: Bool? = nil
    var audioOutputDeviceUID: String? = nil
    var audioExclusiveMode: Bool? = nil
    var mediaKeysEnabled: Bool? = nil
    var seekStepSeconds: Int? = nil
}

extension ServerConfig {
    var effectivePlaybackEngine: PlaybackEngine { playbackEngine ?? .mpv }
    var effectiveCrossfadeEnabled: Bool { automixEnabled ?? false }
    var effectiveCrossfadeFadeDuration: Double {
        CrossfadeMath.clampDuration(automixFadeDuration ?? CrossfadeMath.defaultDuration)
    }
    var effectiveCrossfadeApplyToAlbums: Bool { automixApplyToAlbums ?? false }
    var effectiveReplayGainMode: ReplayGainMode {
        replayGainMode ?? (automixReplayGainEnabled.map { $0 ? .track : .off } ?? .off)
    }
    var effectiveReplayGainPreampDB: Float {
        PlaybackLoudness.clampPreamp(replayGainPreampDB ?? PlaybackLoudness.defaultPreampDB)
    }
    var effectiveSilenceTrimMode: SilenceTrimMode { silenceTrimMode ?? .off }
    var effectiveNextTrackPreloadingEnabled: Bool { nextTrackPreloadingEnabled ?? true }
    var effectiveDiscordRichPresenceEnabled: Bool { discordRichPresenceEnabled ?? false }
    var effectiveDiscordShowPaused: Bool { discordShowPaused ?? true }
    var effectiveLyricsFontSize: LyricsFontSize { lyricsFontSize ?? .standard }
    var effectiveLyricsAnimationMotion: LyricsAnimationMotion { lyricsAnimationMotion ?? .smooth }
    var effectiveLyricsBlurEnabled: Bool { lyricsBlurEnabled ?? true }
    var effectiveLyricsDefaultOffset: Double { lyricsDefaultOffset ?? 0.0 }
    var effectiveAutoReconnectEnabled: Bool { autoReconnectEnabled ?? true }
    var effectiveForceOfflineMode: Bool { forceOfflineMode ?? false }
    var effectiveDownloadTranscoded: Bool { downloadTranscoded ?? true }
    var effectiveCacheStarredSongs: Bool { cacheStarredSongs ?? false }
    var effectiveCacheStarredAlbums: Bool { cacheStarredAlbums ?? false }
    var effectiveCacheStarredArtists: Bool { cacheStarredArtists ?? false }
    var effectiveCachePlaylists: Bool { cachePlaylists ?? false }
    var effectiveTrackNotificationsEnabled: Bool { trackNotificationsEnabled ?? false }
    var effectiveAudioExclusiveMode: Bool { audioExclusiveMode ?? false }
    var effectiveMediaKeysEnabled: Bool { mediaKeysEnabled ?? true }
    var effectiveSeekStepSeconds: Int {
        let allowed = [5, 10, 15, 30]
        guard let value = seekStepSeconds, allowed.contains(value) else { return 10 }
        return value
    }
    var effectiveSuppressOfflinePrompts: Bool {
        get {
            suppressOfflinePrompts ?? (suppressPendingMutations ?? false)
        }
        set {
            suppressOfflinePrompts = newValue
            suppressPendingMutations = newValue
        }
    }
    var effectiveSuppressOfflineActionWarning: Bool {
        get { suppressOfflineActionWarning ?? false }
        set { suppressOfflineActionWarning = newValue }
    }
    var effectiveSuppressServerScanWarning: Bool {
        suppressServerScanWarning ?? false
    }
    var effectiveAdaptiveCellularDataEnabled: Bool {
        adaptiveCellularDataEnabled ?? true
    }

    static var empty: ServerConfig {
        ServerConfig(
            url: "",
            username: "",
            authMode: .token,
            cacheEnabled: true,
            maxBitRate: 0,
            serverName: ""
        )
    }
}
