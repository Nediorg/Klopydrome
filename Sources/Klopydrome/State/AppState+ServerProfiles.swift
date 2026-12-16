import Foundation
import NavidromeClient

extension AppState {
    func loadProfiles() {
        if let profilesData = UserDefaults.standard.data(forKey: "serverProfiles"),
           let decoded = try? JSONDecoder().decode([ServerProfile].self, from: profilesData) {
            serverProfiles = decoded
        }
        if let activeUUIDString = UserDefaults.standard.string(forKey: "activeProfileID"),
           let uuid = UUID(uuidString: activeUUIDString) {
            activeProfileID = uuid
        }
        migrateLegacyServerProfileIfNeeded()
        if activeProfileID == nil, let first = serverProfiles.first {
            activeProfileID = first.id
        }
        if serverConfig.url.isEmpty, let active = activeProfile {
            applyProfileToConfig(active)
        }
    }

    func applyProfileToConfig(_ profile: ServerProfile) {
        serverConfig.url = profile.url
        serverConfig.username = profile.username
        serverConfig.authMode = profile.authMode
        serverConfig.serverName = profile.name
        serverConfig.allowInsecureHTTP = profile.allowInsecureHTTP
    }

    func persistProfiles() {
        if let data = try? JSONEncoder().encode(serverProfiles) {
            UserDefaults.standard.set(data, forKey: "serverProfiles")
        }
        if let activeProfileID {
            UserDefaults.standard.set(activeProfileID.uuidString, forKey: "activeProfileID")
        } else {
            UserDefaults.standard.removeObject(forKey: "activeProfileID")
        }
    }

    func migrateLegacyServerProfileIfNeeded() {
        let migrationKey = "serverProfilesMigrationVersion"
        let currentVersion = UserDefaults.standard.integer(forKey: migrationKey)
        guard currentVersion < 1 else { return }

        if !serverConfig.url.isEmpty && !serverConfig.username.isEmpty && serverProfiles.isEmpty {
            let legacyHost = URL(string: serverConfig.url)?.host ?? "default"
            var profile = ServerProfile(
                name: serverConfig.serverName.isEmpty ? legacyHost : serverConfig.serverName,
                url: serverConfig.url,
                username: serverConfig.username,
                authMode: serverConfig.authMode,
                allowInsecureHTTP: serverConfig.allowInsecureHTTP ?? serverConfig.url.hasPrefix("http://"),
                lastConnectedAt: Date()
            )

            let fm = FileManager.default

            let legacyCache = CacheManager.root(forServer: legacyHost)
            let newCache = CacheManager.root(forServer: profile.storageKey)
            if fm.fileExists(atPath: legacyCache.path) && !fm.fileExists(atPath: newCache.path) {
                do {
                    try fm.createDirectory(at: newCache.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: legacyCache, to: newCache)
                } catch {
                    profile.storageKey = legacyHost
                }
            }

            let legacyStoreDir = SwiftDataOfflineRepository.serverDirectory(forServer: legacyHost, create: false)
            let newStoreDir = SwiftDataOfflineRepository.serverDirectory(forServer: profile.storageKey, create: false)
            if fm.fileExists(atPath: legacyStoreDir.path) && !fm.fileExists(atPath: newStoreDir.path) {
                do {
                    try fm.createDirectory(at: newStoreDir.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: legacyStoreDir, to: newStoreDir)
                } catch {}
            }

            if let existingPassword = KeychainStore.password(account: profile.username) {
                try? KeychainStore.save(password: existingPassword, account: profile.keychainAccount)
            }

            if let followed = UserDefaults.standard.stringArray(forKey: followedKey) {
                UserDefaults.standard.set(followed, forKey: "\(followedKey).\(profile.storageKey)")
            }
            if let recent = UserDefaults.standard.stringArray(forKey: "recentPlaylists") {
                UserDefaults.standard.set(recent, forKey: "recentPlaylists.\(profile.storageKey)")
            }

            serverProfiles = [profile]
            activeProfileID = profile.id
            persistProfiles()
        }

        UserDefaults.standard.set(1, forKey: migrationKey)
    }

    func switchToProfile(_ profile: ServerProfile) async {
        guard !isSwitchingServer else { return }
        guard activeProfileID != profile.id || client == nil else { return }
        isSwitchingServer = true
        defer { isSwitchingServer = false }

        advanceSessionEpoch()
        teardownActiveSession()
        activeProfileID = profile.id
        persistProfiles()
        loadFollowedPlaylists()

        guard let credentials = savedCredentials(for: profile) else {
            applyProfileToConfig(profile)
            persist()
            let message = profile.authMode == .sso
                ? "Session expired. Sign in again.".localized
                : "Password required.".localized
            await enterDegradedMode(reason: .authRequired(message))
            return
        }

        do {
            try await self.connect(
                url: profile.url,
                credentials: credentials,
                allowInsecureHTTP: profile.allowInsecureHTTP,
                profileName: profile.name,
                profileID: profile.id,
                mutationFlushPolicy: .prompt(.previousSession)
            )
        } catch {
            applyProfileToConfig(profile)
            persist()
            let kind = TransportErrorClassifier.classify(error)
            let reason = healthTracker.recordProbeFailure(kind: kind, message: error.localizedDescription)
            await enterDegradedMode(reason: reason)
        }
    }

    func teardownActiveSession() {
        cancelActiveSessionTasks()
        resetSessionPlayback()
        resetSessionStores()
    }

    private func cancelActiveSessionTasks() {
        suspendSessionTasks(stopReconnect: true, cancelPlaybackSupport: true)

        for tokens in downloadCancellationTokens.values {
            for token in tokens.values {
                token.withLock { $0 = true }
            }
        }
        downloadWorkerTask?.cancel()
        downloadWorkerTask = nil
        isProcessingDownloadQueue = false
        activeDownloadWorkerID = nil
    }

    private func resetSessionPlayback() {
        discordRichPresence.clear()
        discordConnectionStatus = .idle
        discordSnoozeSongID = nil
        discordAlbumArtworkURLs = [:]
        discordArtworkUnavailableAlbumIDs = []
        discordArtworkLoadingAlbumIDs = []

        player.stop()
        player.clearHistory()
        player.setQueue([])
        player.isCaching = false
        player.cookieHeaderProvider = nil
        player.onRemoteStreamError = nil
    }

    private func resetSessionStores() {
        CoverArtStore.shared.clearMemoryCache()
        CoverArtStore.shared.configure(client: nil, cache: nil)
        TrackFileExporter.shared.clearEnvironment()
        MiniPlayerVariableBlurCache.shared.clear()
        clearInMemoryCaches()
        lyrics.reset()

        library = LibraryCache()
        playlistLoadStates = [:]
        availableGenres = []
        isLoadingFollowedPlaylists = true
        followedPlaylistIDs = []
        isLoadingFollowedPlaylists = false
        withMutation(keyPath: \.starOverrides) { starOverrides = [:] }
        withMutation(keyPath: \.ratingOverrides) { ratingOverrides = [:] }

        downloadingSongIDs = []
        downloadingSongs = []
        activeDownloadTasks = []
        downloadProgress = [:]
        downloadedSongs = []
        cancelledDownloads = []
        activeCacheTasks = []
        downloadCancellationTokens = [:]
        offlineRepository = nil
        currentOfflineHost = nil
        offlineMutationStore = nil
        cachedStreamKeys = []
        cachedStreamKeysSeeded = false

        client = nil
        navidrome = nil
        cache = nil
        healthTracker.reset()
        updateConnectionState(.unconfigured)
        cachedKeychainPassword = nil
        cachedKeychainAccount = nil
        didReadKeychainPassword = false

        nav.history = []
        nav.selected = .home
        nav.selectedPlaylist = nil
        nav.searchQuery = ""
        sessionGeneration += 1
    }

    func deleteProfile(_ profile: ServerProfile) {
        let wasActive = activeProfileID == profile.id
        KeychainStore.delete(account: profile.keychainAccount)
        KeychainStore.delete(account: profile.ssoKeychainAccount)
        serverProfiles.removeAll { $0.id == profile.id }
        Task { @MainActor in
            await SSOWebDataStoreManager.removeStore(for: profile.id)
        }
        let usernameStillUsed = serverProfiles.contains { $0.username == profile.username }
        if !usernameStillUsed {
            KeychainStore.delete(account: profile.username)
        }
        let storageKeyInUse = serverProfiles.contains { $0.storageKey == profile.storageKey }
        if wasActive {
            activeProfileID = nil
            teardownActiveSession()
        }
        persistProfiles()

        if !storageKeyInUse {
            let cacheRoot = CacheManager.root(forServer: profile.storageKey)
            let storeDir = SwiftDataOfflineRepository.serverDirectory(forServer: profile.storageKey, create: false)
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: cacheRoot)
                try? FileManager.default.removeItem(at: storeDir)
            }
        }

        if wasActive {
            if let next = serverProfiles.first {
                Task { [weak self] in
                    guard let self else { return }
                    while self.isSwitchingServer {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    if self.serverProfiles.contains(where: { $0.id == next.id }) {
                        await self.switchToProfile(next)
                    }
                }
            } else {
                disconnect()
            }
        }
    }

    func passwordForProfile(_ profile: ServerProfile) -> String? {
        if let pw = KeychainStore.password(account: profile.keychainAccount), !pw.isEmpty {
            return pw
        }
        return nil
    }

    func ssoCredentials(for profile: ServerProfile? = nil) -> SSOSessionCredentials? {
        let account: String
        if let target = profile ?? activeProfile {
            account = target.ssoKeychainAccount
        } else if !serverConfig.url.isEmpty, !serverConfig.username.isEmpty {
            account = "sso:\(ServerProfile.makeStorageKey(url: serverConfig.url, username: serverConfig.username))"
        } else {
            return nil
        }
        guard let raw = KeychainStore.password(account: account),
              let data = raw.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(SSOSessionCredentials.self, from: data)
    }

    func savedCredentials(for profile: ServerProfile? = nil) -> SavedServerCredentials? {
        let target = profile ?? activeProfile
        let mode = target?.authMode ?? serverConfig.authMode
        if mode == .sso {
            guard let credentials = ssoCredentials(for: target) else { return nil }
            return .sso(credentials)
        }
        guard let password = passwordForLoginPrefill(for: target) else { return nil }
        return .password(
            username: target?.username ?? serverConfig.username,
            password: password,
            authMode: mode
        )
    }

    func passwordForLoginPrefill(for profile: ServerProfile? = nil) -> String? {
        if let target = profile ?? activeProfile {
            guard let pw = passwordForProfile(target) else { return nil }
            cachedKeychainAccount = target.keychainAccount
            cachedKeychainPassword = pw
            didReadKeychainPassword = true
            return pw
        }
        if didReadKeychainPassword, cachedKeychainAccount == nil { return cachedKeychainPassword }
        didReadKeychainPassword = true
        if serverProfiles.isEmpty, !serverConfig.username.isEmpty {
            cachedKeychainAccount = nil
            cachedKeychainPassword = KeychainStore.password(account: serverConfig.username)
            return cachedKeychainPassword
        }
        return nil
    }
}
