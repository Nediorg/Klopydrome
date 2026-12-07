import SwiftUI
import NavidromeClient

struct CacheSettingsView: View {
    @Environment(AppState.self) private var app
    @State private var showConfirmation = false
    @State private var usedStreams = 0
    @State private var usedTotal = 0
    @State private var usedCovers = 0
    @State private var usedMetadata = 0
    @State private var reloadToken = 0
    private let mib = 1024 * 1024
    private let gib = 1024 * 1024 * 1024
    private var defaultStreamBytes: Int { CacheLimits.default.maxStreamsBytes }
    private var defaultTotalBytes: Int { CacheLimits.default.maxTotalBytes }
    private var configuredStreamLimit: Int? {
        app.serverConfig.streamCacheLimitBytes
    }
    private var configuredTotalLimit: Int? {
        app.serverConfig.totalCacheLimitBytes
    }
    private var effectiveTotalLimit: Int {
        max(configuredTotalLimit ?? defaultTotalBytes, configuredStreamLimit ?? 0)
    }
    private var effectiveStreamLimit: Int {
        min(configuredStreamLimit ?? defaultStreamBytes, effectiveTotalLimit)
    }

    private var cacheStarredSongsBinding: Binding<Bool> {
        Binding(
            get: { app.serverConfig.effectiveCacheStarredSongs },
            set: { enabled in
                app.serverConfig.cacheStarredSongs = enabled
                if enabled {
                    app.cacheAllStarredSongs()
                }
            }
        )
    }

    private var cacheStarredAlbumsBinding: Binding<Bool> {
        Binding(
            get: { app.serverConfig.effectiveCacheStarredAlbums },
            set: { enabled in
                app.serverConfig.cacheStarredAlbums = enabled
                if enabled {
                    app.cacheAllStarredAlbums()
                }
            }
        )
    }

    private var cacheStarredArtistsBinding: Binding<Bool> {
        Binding(
            get: { app.serverConfig.effectiveCacheStarredArtists },
            set: { enabled in
                app.serverConfig.cacheStarredArtists = enabled
                if enabled {
                    app.cacheAllStarredArtists()
                }
            }
        )
    }

    private var cachePlaylistsBinding: Binding<Bool> {
        Binding(
            get: { app.serverConfig.effectiveCachePlaylists },
            set: { enabled in
                app.serverConfig.cachePlaylists = enabled
                if enabled {
                    app.cacheAllPlaylists()
                }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Save played tracks".localized,
                    isOn: Bindable(app).serverConfig.cacheEnabled
                )
                Toggle(
                    "Favorite tracks".localized,
                    isOn: cacheStarredSongsBinding
                )
                .disabled(!app.serverConfig.cacheEnabled)
                Toggle(
                    "Favorite albums".localized,
                    isOn: cacheStarredAlbumsBinding
                )
                .disabled(!app.serverConfig.cacheEnabled)
                Toggle(
                    "Favorite artists".localized,
                    isOn: cacheStarredArtistsBinding
                )
                .disabled(!app.serverConfig.cacheEnabled)
                Toggle(
                    "Favorite playlists".localized,
                    isOn: cachePlaylistsBinding
                )
                .disabled(!app.serverConfig.cacheEnabled)
            } header: {
                Text("Automatic Caching".localized)
            } footer: {
                Text(
                    "Automatically saves selected library items for playback without internet.".localized
                )
            }

            Section("Cache usage".localized) {
                CacheUsageOverview(
                    usedStreams: usedStreams,
                    usedCovers: usedCovers,
                    usedMetadata: usedMetadata,
                    usedTotal: usedTotal,
                    totalLimit: effectiveTotalLimit
                )

                Menu("Clear Cache".localized) {
                    Button("Clear Playback Cache".localized) {
                        Task {
                            await app.clearAudioPlaybackCache()
                            reloadToken &+= 1
                        }
                    }
                    Button("Clear Cover Art".localized) {
                        Task {
                            await app.clearCoverCache()
                            reloadToken &+= 1
                        }
                    }
                    Divider()
                    Button("Clear All Cache…".localized, role: .destructive) {
                        showConfirmation = true
                    }
                }
                .fixedSize()
            }

            Section("Cache Limits".localized) {
                CacheBudgetSection(
                    title: "Audio Cache".localized,
                    selectedLimit: configuredStreamLimit,
                    automaticValue: defaultStreamBytes,
                    choices: CacheLimitPreset.all,
                    onSelect: selectStreamLimit
                )
                CacheBudgetSection(
                    title: "Total Cache".localized,
                    selectedLimit: configuredTotalLimit,
                    automaticValue: defaultTotalBytes,
                    choices: CacheLimitPreset.all,
                    onSelect: selectTotalLimit
                )
            }
        }
        .formStyle(.grouped)
        .padding()
        .onChange(of: app.serverConfig) { _, _ in
            if !app.serverConfig.cacheEnabled { app.cancelAutomaticPlaybackCache() }
            Task { await app.applyCacheLimits() }
            app.persist()
        }
        .task(id: "\(reloadToken)|\(app.sessionGeneration)") {
            normalizeCacheLimits()
            await reloadUsage()
        }
        .confirmationDialog(
            "Clear All Cache?".localized,
            isPresented: $showConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear".localized, role: .destructive) {
                Task {
                    await app.clearCache()
                    try? await Task.sleep(for: .milliseconds(400))
                    reloadToken &+= 1
                }
            }
            Button("Cancel".localized, role: .cancel) {}
        } message: {
            Text("All cached songs, artwork, and metadata will be deleted.".localized)
        }
    }

    private func selectStreamLimit(_ limit: Int?) {
        app.serverConfig.streamCacheLimitBytes = limit
        guard let limit else { return }
        let total = app.serverConfig.totalCacheLimitBytes ?? defaultTotalBytes
        if total < limit { app.serverConfig.totalCacheLimitBytes = limit }
    }

    private func selectTotalLimit(_ limit: Int?) {
        let total = limit ?? defaultTotalBytes
        app.serverConfig.totalCacheLimitBytes = limit
        guard let streamLimit = app.serverConfig.streamCacheLimitBytes,
              streamLimit > total else { return }
        app.serverConfig.streamCacheLimitBytes = total
    }

    private func normalizeCacheLimits() {
        let legacyMap: [Int: Int] = [
            500_000_000: 512 * mib,
            1_000_000_000: 1 * gib,
            1_500 * mib: 2 * gib,
            1_500_000_000: 2 * gib,
            2_000 * mib: 2 * gib,
            2_000_000_000: 2 * gib,
            5_000 * mib: 5 * gib,
            5_000_000_000: 5 * gib,
            10_000 * mib: 10 * gib,
            10_000_000_000: 10 * gib,
            25_000 * mib: 25 * gib,
            25_000_000_000: 25 * gib,
            50_000 * mib: 50 * gib,
            50_000_000_000: 50 * gib
        ]
        if let s = app.serverConfig.streamCacheLimitBytes, let migrated = legacyMap[s] {
            app.serverConfig.streamCacheLimitBytes = migrated
        }
        if let t = app.serverConfig.totalCacheLimitBytes, let migrated = legacyMap[t] {
            app.serverConfig.totalCacheLimitBytes = migrated
        }
        guard let streamLimit = app.serverConfig.streamCacheLimitBytes else { return }
        guard let total = app.serverConfig.totalCacheLimitBytes else {
            if streamLimit > defaultTotalBytes {
                app.serverConfig.streamCacheLimitBytes = defaultTotalBytes
            }
            return
        }
        if streamLimit > total { app.serverConfig.streamCacheLimitBytes = total }
    }

    private func reloadUsage() async {
        guard let cache = app.cache else { return }
        usedStreams = await cache.bytesAsync(for: .streams)
        usedTotal = await cache.totalBytesAsync()
        usedCovers = await cache.bytesAsync(for: .covers)
        usedMetadata = await cache.bytesAsync(for: .metadata)
    }
}

private struct CacheUsageOverview: View {
    let usedStreams: Int
    let usedCovers: Int
    let usedMetadata: Int
    let usedTotal: Int
    let totalLimit: Int?

    private var effectiveLimit: Int {
        totalLimit ?? CacheLimits.default.maxTotalBytes
    }

    private var knownUsage: Int {
        usedStreams + usedCovers + usedMetadata
    }

    private var unclassifiedUsage: Int {
        max(usedTotal - knownUsage, 0)
    }

    private var scaleBytes: Double {
        Double(max(effectiveLimit, max(usedTotal, knownUsage)))
    }

    private var totalDescription: String {
        ByteCountFormatter.string(fromByteCount: Int64(usedTotal), countStyle: .binary)
    }

    private var limitDescription: String {
        ByteCountFormatter.string(fromByteCount: Int64(effectiveLimit), countStyle: .binary)
    }

    private var segments: [CacheUsageSegment] {
        [
            .init(title: "Audio".localized, bytes: usedStreams, color: .red),
            .init(title: "Covers".localized, bytes: usedCovers, color: .orange),
            .init(title: "Metadata".localized, bytes: usedMetadata, color: .yellow),
            .init(title: "Other".localized, bytes: unclassifiedUsage, color: .secondary)
        ].filter { $0.bytes > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Application cache".localized)
                    .fontWeight(.medium)
                Spacer()
                Text(L10n.format("format.storage.used", totalDescription, limitDescription))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(.quaternary)

                    HStack(spacing: 1) {
                        ForEach(segments) { segment in
                            segment.color
                                .frame(width: segment.width(in: proxy.size.width, scale: scaleBytes))
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            .frame(height: 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Cache usage".localized)
            .accessibilityValue(L10n.format("format.storage.accessibilityValue", totalDescription, limitDescription))

            if segments.isEmpty {
                Text("Cache is empty.".localized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    ForEach(segments) { segment in
                        CacheUsageLegendItem(segment: segment)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct CacheUsageSegment: Identifiable {
    let title: String
    let bytes: Int
    let color: Color

    var id: String { title }

    func width(in availableWidth: Double, scale: Double) -> Double {
        guard scale > 0 else { return 0 }
        let fraction = min(max(Double(bytes) / scale, 0), 1)
        return max(availableWidth * fraction, 2)
    }
}

private struct CacheUsageLegendItem: View {
    let segment: CacheUsageSegment

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(segment.color)
                .frame(width: 7, height: 7)
            Text("\(segment.title.localized) \(format(segment.bytes))")
                .monospacedDigit()
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private func format(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
    }
}

private struct CacheBudgetSection: View {
    let title: String
    let selectedLimit: Int?
    let automaticValue: Int
    let choices: [CacheLimitPreset]
    let onSelect: (Int?) -> Void

    private var automaticDescription: String {
        CacheLimitPreset.title(for: automaticValue)
            ?? ByteCountFormatter.string(
                fromByteCount: Int64(automaticValue),
                countStyle: .binary
            )
    }

    private var limitDescription: String {
        CacheLimitPreset.title(for: selectedLimit ?? automaticValue)
            ?? ByteCountFormatter.string(
                fromByteCount: Int64(selectedLimit ?? automaticValue),
                countStyle: .binary
            )
    }

    private var displayChoices: [CacheLimitPreset] {
        guard let selectedLimit,
              !choices.contains(where: { $0.bytes == selectedLimit }) else {
            return choices
        }
        return [.init(bytes: selectedLimit, title: limitDescription)] + choices
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title.localized)

            Spacer()

            Picker(
                L10n.format("format.storage.limitTitle", title.localized),
                selection: Binding(get: { selectedLimit }, set: onSelect)
            ) {
                Text(L10n.format("format.storage.automaticLimit", automaticDescription.localized)).tag(Int?.none)
                Divider()
                ForEach(displayChoices) { preset in
                    Text(preset.title.localized).tag(Optional(preset.bytes))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 140, alignment: .trailing)
            .accessibilityLabel(L10n.format("format.storage.limitTitle", title.localized))
            .accessibilityValue(selectedLimit == nil
                ? L10n.format("format.storage.automaticLimit", automaticDescription.localized)
                : limitDescription.localized)
        }
        .padding(.vertical, 2)
    }
}

private struct CacheLimitPreset: Identifiable {
    let bytes: Int
    let title: String

    var id: Int { bytes }

    static let all: [CacheLimitPreset] = [
        512 * 1024 * 1024,
        1 * 1024 * 1024 * 1024,
        2 * 1024 * 1024 * 1024,
        5 * 1024 * 1024 * 1024,
        10 * 1024 * 1024 * 1024,
        25 * 1024 * 1024 * 1024,
        50 * 1024 * 1024 * 1024
    ].map { bytes in
        let title = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
        return CacheLimitPreset(bytes: bytes, title: title)
    }

    init(bytes: Int, title: String) {
        self.bytes = bytes
        self.title = title
    }

    static func title(for bytes: Int) -> String? {
        all.first(where: { $0.bytes == bytes })?.title
    }
}
