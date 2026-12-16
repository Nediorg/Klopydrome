import Foundation
import NavidromeClient
import Observation
import os
import SwiftUI

@MainActor
@Observable
final class AppState {
    var client: SubsonicClient?
    var navidrome: NavidromeAPI?
    var cache: CacheManager?
    var offlineRepository: (any OfflineRepository)?
    var currentOfflineHost: String?
    @ObservationIgnored var setupOfflineRepositoryTask: (host: String, epoch: UUID, task: Task<Void, Never>)?
    @ObservationIgnored var offlineMutationStore: OfflineMutationStore?
    @ObservationIgnored var downloadCancellationTokens: [String: [UUID: OSAllocatedUnfairLock<Bool>]] = [:]
    var serverConfig: ServerConfig = .empty
    var serverProfiles: [ServerProfile] = []
    var activeProfileID: UUID?
    var isSwitchingServer = false
    var isAddingServer = false
    var ssoReauthTarget: SSOReauthTarget?
    var sessionGeneration = 0

    var activeProfile: ServerProfile? {
        serverProfiles.first(where: { $0.id == activeProfileID })
    }

    var effectiveStorageKey: String {
        activeProfile?.storageKey ?? (serverConfig.url.isEmpty ? "default" : (URL(string: serverConfig.url)?.host ?? "default"))
    }

    var player = Player()
    let discordRichPresence = DiscordRichPresence()
    var discordConnectionStatus: DiscordRPCTransport.ConnectionStatus = .idle
    var discordSnoozeSongID: String?
    @ObservationIgnored var discordAlbumArtworkURLs: [String: URL] = [:]
    @ObservationIgnored var discordArtworkUnavailableAlbumIDs: Set<String> = []
    @ObservationIgnored var discordArtworkLoadingAlbumIDs: Set<String> = []
    var lyrics = LyricsStore()
    var nav = NavigationState()
    var library = LibraryCache()
    private static let maxPlaylistLoadStatesCapacity = 10
    private var playlistLoadStateCache = BoundedCache<PlaylistLoadState>(capacity: maxPlaylistLoadStatesCapacity)
    var playlistLoadStates: [String: PlaylistLoadState] {
        get { playlistLoadStateCache.storage }
        set { playlistLoadStateCache.replace(newValue) }
    }

    func recordPlaylistAccess(_ id: String) {
        playlistLoadStateCache.touch(id)
    }
    @ObservationIgnored var playlistLoadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var playlistLoadTokens: [String: UUID] = [:]

    var availableGenres: [Genre] = []

    func loadGenresIfNeeded() async {
        guard availableGenres.isEmpty, let client else { return }
        let epoch = activeSessionEpoch
        if let genres = try? await client.getGenres(), activeSessionEpoch == epoch {
            availableGenres = genres
        }
    }

    var connectionState: ConnectionState = .unconfigured
    @ObservationIgnored var healthTracker = ServerHealthTracker()
    @ObservationIgnored let circuitGate = AtomicCircuitGate()
    @ObservationIgnored var reconnectLoopTask: Task<Void, Never>?

    var isServerScanning = false
    var isFlushingOfflineMutations = false
    @ObservationIgnored var scanStatusPollingTask: Task<Void, Never>?
    @ObservationIgnored var lastForegroundRefresh: Date = .distantPast
    @ObservationIgnored var lastForegroundProbe: Date = .distantPast

    @ObservationIgnored var cachedKeychainPassword: String?
    @ObservationIgnored var cachedKeychainAccount: String?
    @ObservationIgnored var didReadKeychainPassword = false
    @ObservationIgnored var automaticPlaybackRecording: (song: SubsonicSong, temporaryURL: URL)?

    var isLaunching = true

    var isOnline: Bool { connectionState.isOnline }
    var allowsNetworkRequests: Bool { connectionState.isOnline && client != nil }
    var isManualOffline: Bool { connectionState.isManualOffline }
    var isAuthError: Bool { connectionState.isAuthError }
    var offlineReason: OfflineReason? { connectionState.offlineReason }
    var isConnecting: Bool { connectionState.isConnecting }
    var isReconnecting: Bool { connectionState.isReconnecting }

    var isOfflineSession: Bool {
        get { connectionState.isOfflineSession }
        set {
            if newValue {
                if !connectionState.isOfflineSession {
                    updateConnectionState(.degraded(
                        reason: .serverUnreachable(nil),
                        nextRetryAt: nil,
                        consecutiveFailures: 1
                    ))
                }
            } else if connectionState.isOfflineSession {
                updateConnectionState(client != nil ? .online : .unconfigured)
            }
        }
    }

    struct PlaylistModalRequest: Identifiable {
        let id = UUID()
        let songs: [SubsonicSong]
        let existing: PlaylistSummary?
        let onSaved: (() -> Void)?
    }

    var playlistModalRequest: PlaylistModalRequest?

    var editingSmartPlaylist: SmartPlaylistEditorTarget?

    func openCreatePlaylist(
        songs: [SubsonicSong] = [],
        existing: PlaylistSummary? = nil,
        onSaved: (() -> Void)? = nil
    ) {
        playlistModalRequest = PlaylistModalRequest(songs: songs, existing: existing, onSaved: onSaved)
    }

    func openSmartPlaylistEditor(server: ServerSmartPlaylist? = nil) {
        editingSmartPlaylist = SmartPlaylistEditorTarget(server: server)
    }

    func toggleMiniPlayer() {
        MiniPlayerPanelController.shared.toggle(app: self)
    }

    var shareTarget: ShareTarget?
    var inspectingSong: SubsonicSong?
    var isCommandPalettePresented: Bool = false

    var showLyrics = true
    var queuePanelVisible = false
    var scrobblingEnabled: Bool = UserDefaults.standard.object(forKey: "scrobblingEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(scrobblingEnabled, forKey: "scrobblingEnabled")
        }
    }

    var downloadingSongIDs: Set<String> = []

    var downloadingSongs: [SubsonicSong] = []

    var activeDownloadTasks: [DownloadTask] = []
    @ObservationIgnored var isProcessingDownloadQueue = false
    @ObservationIgnored var activeDownloadWorkerID: UUID?
    @ObservationIgnored var downloadWorkerTask: Task<Void, Never>?

    var downloadProgress: [String: Double] = [:]

    var downloadedSongs: [SubsonicSong] = [] {
        didSet {
            cachedArtistCoverLookup = nil
        }
    }

    struct ArtistCoverLookupKey: Equatable {
        let downloadedCount: Int
        let firstDownloadedID: String?
        let lastDownloadedID: String?
        let albumsCount: Int
        let firstAlbumID: String?
        let lastAlbumID: String?
    }

    @ObservationIgnored
    var cachedArtistCoverLookup: (key: ArtistCoverLookupKey, byID: [String: String], byName: [String: String])?

    var overallDownloadProgress: Double? {
        var progresses: [Double] = []

        for task in activeDownloadTasks {
            progresses.append(task.progress(downloadProgress: downloadProgress))
        }

        let taskSongIDs = Set(activeDownloadTasks.flatMap { $0.songs.map(\.id) })
        let standaloneSongs = downloadingSongs.filter { !taskSongIDs.contains($0.id) }
        for song in standaloneSongs {
            progresses.append(downloadProgress[song.id] ?? 0.0)
        }

        if progresses.isEmpty {
            guard !downloadingSongIDs.isEmpty else { return nil }
            progresses = downloadingSongIDs.map { downloadProgress[$0] ?? 0.0 }
        }

        guard !progresses.isEmpty else { return nil }
        let average = progresses.reduce(0.0, +) / Double(progresses.count)
        return min(max(average, 0.0), 1.0)
    }

    var hasDownloadContent: Bool {
        !activeDownloadTasks.isEmpty || !downloadingSongIDs.isEmpty || !downloadedSongs.isEmpty
    }

    var followedPlaylistIDs: Set<String> = [] {
        didSet {
            guard !isLoadingFollowedPlaylists else { return }
            saveFollowedPlaylists()
        }
    }

    @ObservationIgnored
    var isLoadingFollowedPlaylists = false

    var recentPlaylistIDs: [String] {
        get {
            let scopedKey = "\(recentPlaylistsKey).\(effectiveStorageKey)"
            if let scoped = UserDefaults.standard.stringArray(forKey: scopedKey) {
                return scoped
            }
            return serverProfiles.count <= 1
                ? (UserDefaults.standard.stringArray(forKey: recentPlaylistsKey) ?? [])
                : []
        }
        set {
            let scopedKey = "\(recentPlaylistsKey).\(effectiveStorageKey)"
            UserDefaults.standard.set(newValue, forKey: scopedKey)
        }
    }

    var queuePersistenceEnabled = false {
        didSet { UserDefaults.standard.set(queuePersistenceEnabled, forKey: queuePersistenceKey) }
    }

    var activeCacheTasks: Set<String> = []
    var cancelledDownloads: Set<String> = []
    var cachedStreamKeys: Set<String> = [] {
        didSet {
            rebuildCachedStreamStems()
        }
    }
    @ObservationIgnored var cachedStreamStems: Set<String> = []
    var cachedStreamKeysSeeded = false
    @ObservationIgnored var seedCachedStreamKeysTask: Task<Void, Never>?
    let configKey = "serverConfig"
    let followedKey = "followedPlaylists"
    let queuePersistenceKey = "queuePersistenceEnabled"
    let recentPlaylistsKey = "recentPlaylists"

    @ObservationIgnored
    var activeSessionEpoch = UUID()

    @ObservationIgnored var currentCacheTask: Task<Void, Never>?
    @ObservationIgnored var lyricsTask: Task<Void, Never>?
    @ObservationIgnored var scrobbleTask: Task<Void, Never>?
    @ObservationIgnored var warmupTask: Task<Void, Never>?
    @ObservationIgnored
    var queueSaveTask: Task<Void, Never>?
    @ObservationIgnored
    var queueRestoreTask: Task<Void, Never>?
    @ObservationIgnored
    var pendingPlayRequestTask: Task<Void, Never>?

    @ObservationIgnored
    var starOverrides: [String: Bool] = [:]

    @ObservationIgnored
    var ratingOverrides: [String: Int] = [:]

    var isConnected: Bool { client != nil && !connectionState.isOfflineSession }

    var appearance: ColorScheme? {
        switch serverConfig.theme {
        case .dark: return .dark
        case .light: return .light
        default: return nil
        }
    }

    init() {
        configurePlayerLifecycle()
        loadPersisted()
        restorePlaybackExitPreferences()
        applyPlaybackSettings(from: serverConfig)
        loadFollowedPlaylists()
        queuePersistenceEnabled = UserDefaults.standard.object(forKey: queuePersistenceKey) as? Bool ?? false
        NetworkMonitor.shared.onConnectivityRestored = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handleNetworkRestored()
            }
        }
        NetworkMonitor.shared.onConnectivityLost = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handleConnectivityLost()
            }
        }
        NetworkMonitor.shared.onPathChanged = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handleNetworkPathChanged()
            }
        }
        setupMemoryPressureMonitoring()
        TrackFileExporter.shared.configure(environment: trackExportEnvironment)
    }
}

extension AppState {
    @discardableResult
    func advanceSessionEpoch() -> UUID {
        let next = UUID()
        activeSessionEpoch = next
        return next
    }

    func setupMemoryPressureMonitoring() {
        MemoryPressureMonitor.shared.start { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleMemoryPressure()
            }
        }
    }

    func handleMemoryPressure() {
        CoverArtStore.shared.clearMemoryCache()
        MiniPlayerVariableBlurCache.shared.clear()
        clearInMemoryCaches(preserveActivePlaylist: true)
        let cacheManager = cache
        Task {
            await offlineRepository?.clearMemoryCache()
            await cacheManager?.clearInMemoryCaches()
        }
    }

    func clearInMemoryCaches(preserveActivePlaylist: Bool = false) {
        let activePlaylistID: String? = preserveActivePlaylist
            ? (nav.history.last?.playlistID ?? nav.selectedPlaylist?.id)
            : nil
        let keptDetail = activePlaylistID.flatMap { library.playlistDetails[$0] }
        let keptLoadState = activePlaylistID.flatMap { playlistLoadStates[$0] }

        library.albumDetails = [:]
        library.artistDetails = [:]
        library.playlistDetails = [:]
        playlistLoadStates = [:]
        if let activePlaylistID {
            if let keptDetail { library.playlistDetails[activePlaylistID] = keptDetail }
            if let keptLoadState { playlistLoadStates[activePlaylistID] = keptLoadState }
        }
        for (id, task) in playlistLoadTasks where id != activePlaylistID {
            task.cancel()
            playlistLoadTasks.removeValue(forKey: id)
            playlistLoadTokens.removeValue(forKey: id)
        }
        let preserveSongs = preserveActivePlaylist
            && (isOfflineSession || (nav.history.isEmpty && nav.selectedPlaylist == nil && nav.selected == .songs))
        if !preserveSongs {
            library.songs = []
            library.songsLoaded = false
        }
    }

    func loadPersisted() {
        if let data = UserDefaults.standard.data(forKey: configKey),
           let config = try? JSONDecoder().decode(ServerConfig.self, from: data) {
            serverConfig = config
        }
        loadProfiles()
        if !serverConfig.url.isEmpty {
            let initialCache = CacheManager(rootURL: CacheManager.root(forServer: effectiveStorageKey))
            self.cache = initialCache
            attachCacheEvictionHook(to: initialCache)
            configureCoverArt(client: nil, cache: initialCache)
        }
        applyPlaybackSettings(from: serverConfig)
    }

    func applyPlaybackSettings(from config: ServerConfig) {
        let isExclusiveMPV = config.effectivePlaybackEngine == .mpv && config.effectiveAudioExclusiveMode
        player.configureCrossfade(
            enabled: config.effectiveCrossfadeEnabled,
            fadeDuration: config.effectiveCrossfadeFadeDuration,
            applyToAlbums: config.effectiveCrossfadeApplyToAlbums
        )
        player.configureReplayGain(
            mode: isExclusiveMPV ? .off : config.effectiveReplayGainMode,
            preampDB: config.effectiveReplayGainPreampDB
        )
        player.configureSilenceTrim(mode: isExclusiveMPV ? .off : config.effectiveSilenceTrimMode)
        player.configureNextTrackPreloading(enabled: config.effectiveNextTrackPreloadingEnabled)
        player.configureAudioOutput(
            deviceUID: config.audioOutputDeviceUID,
            exclusiveMode: isExclusiveMPV
        )
        player.configureMediaKeys(enabled: config.effectiveMediaKeysEnabled)
    }

    func configureCoverArt(client: SubsonicClient?, cache: CacheManager?) {
        CoverArtStore.shared.configure(
            client: client,
            cache: cache,
            coverResolution: serverConfig.coverResolution ?? .high,
            adaptiveCellularDataEnabled: serverConfig.effectiveAdaptiveCellularDataEnabled
        )
    }

    func suspendSessionTasks(
        stopReconnect: Bool = true,
        cancelPlaybackSupport: Bool = false,
        clearPlaylistStates: Bool = true
    ) {
        if stopReconnect {
            stopReconnectLoop()
        }
        warmupTask?.cancel()
        warmupTask = nil
        stopScanStatusPolling()
        cancelPlaylistLoads(clearStates: clearPlaylistStates)
        lyricsTask?.cancel()
        lyricsTask = nil
        if cancelPlaybackSupport {
            pendingPlayRequestTask?.cancel()
            pendingPlayRequestTask = nil
            cancelAutomaticPlaybackCache()
            currentCacheTask?.cancel()
            currentCacheTask = nil
            scrobbleTask?.cancel()
            scrobbleTask = nil
            queueSaveTask?.cancel()
            queueSaveTask = nil
            queueRestoreTask?.cancel()
            queueRestoreTask = nil
        }
    }

    func isTransientTransportError(_ error: Error) -> Bool {
        if let subsonic = error as? SubsonicError, subsonic == .offline { return true }
        switch TransportErrorClassifier.classify(error) {
        case .noNetwork, .serverUnreachable, .serverError:
            return true
        case .authFailure, .clientError, .cancelled:
            return false
        }
    }

    func replaceFavorites(
        artists: [Artist]? = nil,
        albums: [SubsonicAlbum]? = nil,
        songs: [SubsonicSong]? = nil,
        markLoaded: Bool = true
    ) {
        if let artists { library.favoritesArtists = artists }
        if let albums { library.favoritesAlbums = albums }
        if let songs { library.favoritesSongs = songs }
        if markLoaded && (artists != nil || albums != nil || songs != nil) {
            library.favoritesLoaded = true
        }
    }

    func persist() {
        if let data = try? JSONEncoder().encode(serverConfig) {
            UserDefaults.standard.set(data, forKey: configKey)
        }
    }
}
