import Foundation
import NavidromeClient

enum DiagnosticsReport {
    struct Input {
        let appVersion: String
        let appBuild: String
        let macOSVersion: String
        let audioEngine: String
        let audioOutputDevice: String
        let audioExclusiveMode: Bool
        let streamCodec: String
        let streamBitrate: String
        let crossfadeEnabled: Bool
        let replayGainMode: String
        let serverType: String
        let serverVersion: String
        let serverAPIVersion: String
        let isOpenSubsonic: Bool
        let openSubsonicExtensions: [String]
        let cacheStreamsBytes: Int
        let cacheCoversBytes: Int
        let cacheMetadataBytes: Int
        let cacheTotalBytes: Int
    }

    static func render(_ input: Input) -> String {
        let formatBytes: (Int) -> String = { bytes in
            ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
        }
        let extensions = input.openSubsonicExtensions.isEmpty
            ? "none"
            : input.openSubsonicExtensions.joined(separator: ", ")
        let lines = [
            "App: \(input.appVersion) (\(input.appBuild))",
            "macOS: \(input.macOSVersion)",
            "Audio Engine: \(input.audioEngine)",
            "Output Device: \(input.audioOutputDevice)",
            "Exclusive Mode: \(input.audioExclusiveMode ? "on" : "off")",
            "Streaming: \(input.streamCodec) / \(input.streamBitrate)",
            "Crossfade: \(input.crossfadeEnabled ? "on" : "off")",
            "ReplayGain: \(input.replayGainMode)",
            "Server: \(input.serverType) \(input.serverVersion) (API \(input.serverAPIVersion), OpenSubsonic: \(input.isOpenSubsonic ? "yes" : "no"))",
            "Extensions: \(extensions)",
            "Cache: total \(formatBytes(input.cacheTotalBytes)) (audio \(formatBytes(input.cacheStreamsBytes)), covers \(formatBytes(input.cacheCoversBytes)), metadata \(formatBytes(input.cacheMetadataBytes)))"
        ]
        return lines.joined(separator: "\n")
    }

    @MainActor
    static func build(from app: AppState) async -> String {
        let info = Bundle.main.infoDictionary
        let appVersion = (info?["CFBundleShortVersionString"] as? String) ?? "unknown"
        let appBuild = (info?["CFBundleVersion"] as? String) ?? "unknown"
        let config = app.serverConfig
        let outputDevice = AudioOutputDevices.deviceName(for: config.audioOutputDeviceUID)
            ?? (config.audioOutputDeviceUID?.isEmpty == false ? "Disconnected device" : "System Default")
        let bitrate = config.maxBitRate > 0 ? "\(config.maxBitRate) kbps" : "Original"
        let codec = (config.format?.isEmpty == false ? config.format : nil) ?? "Original"
        let effectiveExclusive = app.player.engineKind == .mpv && app.player.audioExclusiveMode
        let effectiveCrossfade = app.player.engineKind == .mpv
            && app.player.crossfadeEnabled
            && !effectiveExclusive

        let streamsBytes = await app.cache?.bytesAsync(for: .streams) ?? 0
        let coversBytes = await app.cache?.bytesAsync(for: .covers) ?? 0
        let metadataBytes = await app.cache?.bytesAsync(for: .metadata) ?? 0
        let totalBytes = await app.cache?.totalBytesAsync() ?? 0

        let input = Input(
            appVersion: appVersion,
            appBuild: appBuild,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            audioEngine: config.effectivePlaybackEngine.rawValue,
            audioOutputDevice: outputDevice,
            audioExclusiveMode: effectiveExclusive,
            streamCodec: codec,
            streamBitrate: bitrate,
            crossfadeEnabled: effectiveCrossfade,
            replayGainMode: app.player.replayGainMode.rawValue,
            serverType: app.client?.serverType ?? "unknown",
            serverVersion: app.client?.serverVersion ?? "unknown",
            serverAPIVersion: app.client?.serverAPIVersion ?? "unknown",
            isOpenSubsonic: app.client?.isOpenSubsonic ?? false,
            openSubsonicExtensions: app.client?.supportedExtensions.sorted() ?? [],
            cacheStreamsBytes: streamsBytes,
            cacheCoversBytes: coversBytes,
            cacheMetadataBytes: metadataBytes,
            cacheTotalBytes: totalBytes
        )
        return render(input)
    }
}
