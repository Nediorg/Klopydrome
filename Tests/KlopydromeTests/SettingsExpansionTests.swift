import XCTest
import NavidromeClient
@testable import Klopydrome

@MainActor
final class SettingsExpansionTests: XCTestCase {
    func testServerConfigDecodesLegacyPayloadWithSafeDefaults() throws {
        let legacyJSON = """
        {
            "url": "https://music.example.com",
            "username": "alice",
            "authMode": "token",
            "cacheEnabled": true,
            "maxBitRate": 0,
            "serverName": "Home"
        }
        """
        let config = try JSONDecoder().decode(ServerConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(config.effectiveTrackNotificationsEnabled)
        XCTAssertNil(config.audioOutputDeviceUID)
        XCTAssertFalse(config.effectiveAudioExclusiveMode)
        XCTAssertTrue(config.effectiveMediaKeysEnabled)
        XCTAssertEqual(config.effectiveSeekStepSeconds, 10)
        XCTAssertFalse(config.effectiveCachePlaylists)
    }

    func testEffectiveSeekStepSecondsValidatesAllowedPresets() {
        var config = ServerConfig.empty
        for preset in [5, 10, 15, 30] {
            config.seekStepSeconds = preset
            XCTAssertEqual(config.effectiveSeekStepSeconds, preset)
        }
        config.seekStepSeconds = 7
        XCTAssertEqual(config.effectiveSeekStepSeconds, 10)
        config.seekStepSeconds = -5
        XCTAssertEqual(config.effectiveSeekStepSeconds, 10)
    }

    func testResetSuppressedWarningsClearsAllFlags() {
        let savedConfigData = UserDefaults.standard.data(forKey: "serverConfig")
        let app = AppState()
        let previousDuplicateAction = app.duplicatePlaylistAction
        defer {
            app.duplicatePlaylistAction = previousDuplicateAction
            if let savedConfigData {
                UserDefaults.standard.set(savedConfigData, forKey: "serverConfig")
            } else {
                UserDefaults.standard.removeObject(forKey: "serverConfig")
            }
        }

        app.serverConfig.suppressOfflinePrompts = true
        app.serverConfig.suppressPendingMutations = true
        app.serverConfig.suppressOfflineActionWarning = true
        app.serverConfig.suppressServerScanWarning = true
        app.duplicatePlaylistAction = .skip
        XCTAssertTrue(app.hasSuppressedWarnings)

        app.resetSuppressedWarnings()

        XCTAssertFalse(app.hasSuppressedWarnings)
        XCTAssertFalse(app.serverConfig.effectiveSuppressOfflinePrompts)
        XCTAssertFalse(app.serverConfig.effectiveSuppressOfflineActionWarning)
        XCTAssertFalse(app.serverConfig.effectiveSuppressServerScanWarning)
        XCTAssertEqual(app.duplicatePlaylistAction, .ask)
    }

    func testMPVDeviceOptionFormatting() {
        XCTAssertEqual(AudioOutputDevices.mpvDeviceOption(for: nil), "auto")
        XCTAssertEqual(AudioOutputDevices.mpvDeviceOption(for: ""), "auto")
        XCTAssertEqual(
            AudioOutputDevices.mpvDeviceOption(for: "BuiltInSpeakerDevice"),
            "coreaudio/BuiltInSpeakerDevice"
        )
    }

    func testExclusiveModeDisablesCrossfadeAndAudioProcessingWithoutMutatingConfig() {
        let app = AppState()
        let song1 = SubsonicSong(id: "s1", title: "One", album: "Album A", duration: 200, albumId: "a1")
        let song2 = SubsonicSong(id: "s2", title: "Two", album: "Album B", duration: 200, albumId: "a2")
        app.player.queue = [song1, song2]
        app.player.currentIndex = 0
        app.player.setEngineKindForTesting(.mpv)

        app.serverConfig.playbackEngine = .mpv
        app.serverConfig.automixEnabled = true
        app.serverConfig.replayGainMode = .track
        app.serverConfig.silenceTrimMode = .strong
        app.serverConfig.audioExclusiveMode = true

        app.applyPlaybackSettings(from: app.serverConfig)

        XCTAssertTrue(app.player.audioExclusiveMode)
        XCTAssertFalse(app.player.shouldCrossfade(to: song2))
        XCTAssertEqual(app.player.replayGainMode, .off)
        XCTAssertEqual(app.player.silenceTrimMode, .off)
        XCTAssertEqual(app.serverConfig.replayGainMode, .track)
        XCTAssertEqual(app.serverConfig.silenceTrimMode, .strong)

        app.serverConfig.audioExclusiveMode = false
        app.applyPlaybackSettings(from: app.serverConfig)

        XCTAssertFalse(app.player.audioExclusiveMode)
        XCTAssertTrue(app.player.shouldCrossfade(to: song2))
        XCTAssertEqual(app.player.replayGainMode, .track)
        XCTAssertEqual(app.player.silenceTrimMode, .strong)
    }

    func testExclusiveModeReleasesHogLockWhenPaused() {
        let engine = MPVPlaybackEngine()
        engine.audioExclusiveMode = true
        XCTAssertFalse(engine.shouldHoldExclusiveAudio)

        engine.setIsPlayingForTesting(true)
        XCTAssertTrue(engine.shouldHoldExclusiveAudio)

        engine.pause()
        XCTAssertFalse(engine.shouldHoldExclusiveAudio)

        engine.play()
        XCTAssertTrue(engine.shouldHoldExclusiveAudio)

        engine.stop()
        XCTAssertFalse(engine.shouldHoldExclusiveAudio)
    }

    func testAOInitFailureDoesNotDeleteOfflineFileAndFallsBackFromExclusiveMode() {
        let player = Player()
        defer { player.stop() }
        let song = SubsonicSong(id: "offline-1", title: "Offline Track", duration: 180)
        player.queue = [song]
        player.currentIndex = 0
        player.setEngineKindForTesting(.mpv)
        player.currentSourceURL = URL(fileURLWithPath: "/tmp/offline-1.flac")
        player.configureAudioOutput(deviceUID: "SomeDAC", exclusiveMode: true)
        player.mpvFallbackError = "ao_init_failed"

        var localFailureInvoked = false
        player.onLocalFilePlaybackFailed = { _ in localFailureInvoked = true }

        player.handleEngineFailure("AO init failed")

        XCTAssertFalse(localFailureInvoked)
        XCTAssertFalse(player.audioExclusiveMode)
        XCTAssertFalse(player.mpvEngine.audioExclusiveMode)
        XCTAssertEqual(player.audioOutputDeviceUID, "SomeDAC")
    }

    func testTrackNotificationSubtitleJoinsArtistAndAlbum() {
        let full = SubsonicSong(id: "1", title: "Song", album: "Album", artist: "Artist")
        XCTAssertEqual(TrackNotificationCenter.subtitle(for: full), "Artist — Album")

        let artistOnly = SubsonicSong(id: "2", title: "Song", album: nil, artist: "Artist")
        XCTAssertEqual(TrackNotificationCenter.subtitle(for: artistOnly), "Artist")

        let empty = SubsonicSong(id: "3", title: "Song", album: "", artist: "   ")
        XCTAssertEqual(TrackNotificationCenter.subtitle(for: empty), "")
    }

    func testDiagnosticsReportRendersSanitizedSummary() {
        let report = DiagnosticsReport.render(
            DiagnosticsReport.Input(
                appVersion: "1.2.3",
                appBuild: "42",
                macOSVersion: "Version 15.3",
                audioEngine: "mpv",
                audioOutputDevice: "External DAC",
                audioExclusiveMode: true,
                streamCodec: "flac",
                streamBitrate: "Original",
                crossfadeEnabled: false,
                replayGainMode: "track",
                serverType: "navidrome",
                serverVersion: "0.64.2",
                serverAPIVersion: "1.16.1",
                isOpenSubsonic: true,
                openSubsonicExtensions: ["songLyrics", "transcodeOffset"],
                cacheStreamsBytes: 1024,
                cacheCoversBytes: 512,
                cacheMetadataBytes: 256,
                cacheTotalBytes: 1792
            )
        )
        XCTAssertTrue(report.contains("App: 1.2.3 (42)"))
        XCTAssertTrue(report.contains("Audio Engine: mpv"))
        XCTAssertTrue(report.contains("Output Device: External DAC"))
        XCTAssertTrue(report.contains("Exclusive Mode: on"))
        XCTAssertTrue(report.contains("Server: navidrome 0.64.2 (API 1.16.1, OpenSubsonic: yes)"))
        XCTAssertTrue(report.contains("Extensions: songLyrics, transcodeOffset"))
    }
}
