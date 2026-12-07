import SwiftUI
import NavidromeClient

struct PlaybackSettingsView: View {
    @Environment(AppState.self) private var app
    @State private var deviceMonitor = AudioOutputDeviceMonitor()

    private static let seekStepOptions = [5, 10, 15, 30]

    private var isExclusiveMPV: Bool {
        app.serverConfig.effectivePlaybackEngine == .mpv && app.serverConfig.effectiveAudioExclusiveMode
    }

    private var isAudioProcessingUnavailable: Bool {
        app.serverConfig.effectivePlaybackEngine != .mpv || app.serverConfig.effectiveAudioExclusiveMode
    }

    private var crossfadeDuration: Binding<Double> {
        Binding(
            get: { app.serverConfig.effectiveCrossfadeFadeDuration },
            set: { app.serverConfig.automixFadeDuration = $0.rounded() }
        )
    }

    private var replayGainPreamp: Binding<Float> {
        Binding(
            get: { app.serverConfig.effectiveReplayGainPreampDB },
            set: { app.serverConfig.replayGainPreampDB = $0.rounded() }
        )
    }

    private var seekStepBinding: Binding<Int> {
        Binding(
            get: { app.serverConfig.effectiveSeekStepSeconds },
            set: { app.serverConfig.seekStepSeconds = $0 }
        )
    }

    private var missingSelectedDeviceUID: String? {
        guard let selected = app.serverConfig.audioOutputDeviceUID,
              !selected.isEmpty,
              !deviceMonitor.devices.contains(where: { $0.uid == selected }) else {
            return nil
        }
        return selected
    }

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                Picker("Engine".localized, selection: $app.serverConfig.playbackEngine.default(.mpv)) {
                    ForEach(PlaybackEngine.allCases) { engine in
                        Text(engine.label.localized).tag(engine)
                    }
                }

                Picker("Output Device".localized, selection: $app.serverConfig.audioOutputDeviceUID) {
                    Text("System Default".localized).tag(String?.none)
                    if let missingUID = missingSelectedDeviceUID {
                        Text("Unavailable Device".localized).tag(String?.some(missingUID))
                    }
                    if !deviceMonitor.devices.isEmpty {
                        Divider()
                        ForEach(deviceMonitor.devices) { device in
                            Text(device.name).tag(String?.some(device.uid))
                        }
                    }
                }

                Toggle("Exclusive Mode".localized, isOn: $app.serverConfig.audioExclusiveMode.orFalse)
                    .disabled(app.serverConfig.effectivePlaybackEngine != .mpv)
            } header: {
                Text("Player".localized)
            } footer: {
                if app.serverConfig.effectivePlaybackEngine == .avFoundation {
                    Text("Some playback features are unavailable with AVFoundation.".localized)
                } else if isExclusiveMPV {
                    Text("Crossfade and audio processing are unavailable in Exclusive Mode.".localized)
                }
            }

            Section("Streaming".localized) {
                let isOpusUnavailable = app.serverConfig.effectivePlaybackEngine == .avFoundation
                Picker("Codec".localized, selection: $app.serverConfig.format) {
                    Text("Original".localized).tag(String?.none)
                    if !isOpusUnavailable || app.serverConfig.format == "opus" {
                        Text("Opus").tag(String?.some("opus"))
                    }
                    Text("MP3").tag(String?.some("mp3"))
                    Text("M4A (AAC)").tag(String?.some("m4a"))
                    Text("FLAC").tag(String?.some("flac"))
                }

                Picker("Bitrate".localized, selection: $app.serverConfig.maxBitRate) {
                    Text("Original".localized).tag(0)
                    Text("320 kbps").tag(320)
                    Text("256 kbps").tag(256)
                    Text("192 kbps").tag(192)
                    Text("128 kbps").tag(128)
                    Text("64 kbps").tag(64)
                }

                Toggle(
                    "Cache transcoded tracks".localized,
                    isOn: $app.serverConfig.downloadTranscoded.orTrue
                )

                Toggle(
                    "Preload next song".localized,
                    isOn: $app.serverConfig.nextTrackPreloadingEnabled.orTrue
                )
                .disabled(app.serverConfig.effectivePlaybackEngine != .mpv)
            }

            Section("Playback".localized) {
                Toggle("Auto-scrobbling".localized, isOn: $app.scrobblingEnabled)
                Toggle("Remember queue".localized, isOn: $app.queuePersistenceEnabled)
                Toggle("Use media keys".localized, isOn: $app.serverConfig.mediaKeysEnabled.orTrue)
                Picker("Skip Interval".localized, selection: seekStepBinding) {
                    ForEach(Self.seekStepOptions, id: \.self) { seconds in
                        Text(L10n.format("format.duration.seconds", seconds)).tag(seconds)
                    }
                }
            }

            Section {
                Toggle("Enable Crossfade".localized, isOn: $app.serverConfig.automixEnabled.orFalse)
                Toggle("Enable in Albums".localized, isOn: $app.serverConfig.automixApplyToAlbums.orFalse)
                    .disabled(!app.serverConfig.effectiveCrossfadeEnabled)
                HStack {
                    Text("Duration".localized)
                    Slider(value: crossfadeDuration, in: 1...12)
                    Text(L10n.format("format.duration.seconds", Int(app.serverConfig.effectiveCrossfadeFadeDuration)))
                        .monospacedDigit()
                        .frame(width: 32, alignment: .trailing)
                }
                .disabled(!app.serverConfig.effectiveCrossfadeEnabled)
            } header: {
                Text("Crossfade".localized)
            } footer: {
                Text("Fades into the next song before the current one ends.".localized)
            }
            .disabled(isAudioProcessingUnavailable)

            Section {
                Picker(
                    "Volume Correction (ReplayGain)".localized,
                    selection: $app.serverConfig.replayGainMode.default(.off)
                ) {
                    ForEach(ReplayGainMode.allCases) { mode in
                        Text(mode.label.localized).tag(mode)
                    }
                }
                HStack {
                    Text("Preamp".localized)
                    Slider(value: replayGainPreamp, in: PlaybackLoudness.preampRange)
                    Text(L10n.format("format.gain.decibels", Double(app.serverConfig.effectiveReplayGainPreampDB)))
                        .monospacedDigit()
                        .frame(width: 56, alignment: .trailing)
                }
                .disabled(app.serverConfig.effectiveReplayGainMode == .off)
                Picker("Trim Trailing Silence".localized, selection: $app.serverConfig.silenceTrimMode.default(.off)) {
                    ForEach(SilenceTrimMode.allCases) { mode in
                        Text(mode.label.localized).tag(mode)
                    }
                }
            } header: {
                Text("Audio Processing".localized)
            } footer: {
                Text("Normalizes playback volume using ReplayGain tags.".localized)
            }
            .disabled(isAudioProcessingUnavailable)

            Section {
                HStack {
                    Text("Time Offset".localized)
                    Spacer()
                    let currentOffsetMs = Int((app.serverConfig.effectiveLyricsDefaultOffset * 1000).rounded())
                    Text(String(format: "%+d ms".localized, currentOffsetMs))
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Stepper("Time Offset".localized, onIncrement: {
                        let offsetMilliseconds = currentOffsetMs + 50
                        app.serverConfig.lyricsDefaultOffset = Double(offsetMilliseconds) / 1000.0
                    }, onDecrement: {
                        let offsetMilliseconds = currentOffsetMs - 50
                        app.serverConfig.lyricsDefaultOffset = Double(offsetMilliseconds) / 1000.0
                    })
                    .labelsHidden()
                    .accessibilityLabel("Time Offset".localized)
                }

                if app.serverConfig.effectiveLyricsDefaultOffset != 0 {
                    Button("Reset Offset".localized) {
                        app.serverConfig.lyricsDefaultOffset = nil
                    }
                }
            } header: {
                Text("Synchronization".localized)
            } footer: {
                Text("Applied to all songs to compensate for audio latency.".localized)
            }
        }
        .formStyle(.grouped)
        .padding()
        .onAppear { deviceMonitor.start() }
        .onDisappear { deviceMonitor.stop() }
        .onChange(of: app.serverConfig) { _, config in
            app.applyPlaybackSettings(from: config)
            app.persist()
        }
    }
}
