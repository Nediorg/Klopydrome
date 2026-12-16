import Foundation
import NavidromeClient

enum MutationFlushPolicy {
    case none
    case silent
    case prompt(AppState.PendingMutationsContext)
}

extension AppState {
    func reconnectIfPossible() async {
        defer { isLaunching = false }
        guard !serverConfig.url.isEmpty else {
            updateConnectionState(.unconfigured)
            return
        }
        if serverConfig.effectiveForceOfflineMode {
            await enterManualOfflineMode()
            return
        }

        let startupEpoch = activeSessionEpoch
        let startupURL = serverConfig.url
        let startupAuthMode = serverConfig.authMode
        let startupProfileID = activeProfileID

        updateConnectionState(.connecting(attempt: 1))
        await hydrateOfflineStoreIfNeeded(preserveExistingLibrary: false)
        guard activeSessionEpoch == startupEpoch,
              serverConfig.url == startupURL,
              activeProfileID == startupProfileID,
              !serverConfig.effectiveForceOfflineMode else { return }

        guard let credentials = savedCredentials() else {
            let message = startupAuthMode == .sso
                ? "Session expired. Sign in again.".localized
                : "Password required.".localized
            await enterDegradedMode(reason: .authRequired(message))
            return
        }

        let pathSatisfied = await NetworkMonitor.shared.waitForInitialPath(timeout: 1.5)
        guard activeSessionEpoch == startupEpoch,
              serverConfig.url == startupURL,
              activeProfileID == startupProfileID,
              !serverConfig.effectiveForceOfflineMode else { return }
        if !pathSatisfied {
            await enterDegradedMode(reason: .noNetwork)
            return
        }

        let context = StartupConnectContext(
            url: startupURL,
            initialCredentials: credentials,
            profileName: activeProfile?.name,
            profileID: startupProfileID,
            startupEpoch: startupEpoch
        )
        await performStartupConnectAttempts(context)
    }

    private struct StartupConnectContext {
        let url: String
        let initialCredentials: SavedServerCredentials
        let profileName: String?
        let profileID: UUID?
        let startupEpoch: UUID
    }

    private func performStartupConnectAttempts(_ ctx: StartupConnectContext) async {
        let allowHTTP = resolvedAllowInsecureHTTP
        for attempt in 1...2 {
            guard activeSessionEpoch == ctx.startupEpoch,
                  !connectionState.isOnline,
                  serverConfig.url == ctx.url,
                  activeProfileID == ctx.profileID,
                  !serverConfig.effectiveForceOfflineMode else { return }
            let attemptCredentials = savedCredentials() ?? ctx.initialCredentials
            updateConnectionState(.connecting(attempt: attempt))
            do {
                try await self.connect(
                    url: ctx.url,
                    credentials: attemptCredentials,
                    allowInsecureHTTP: allowHTTP,
                    profileName: ctx.profileName,
                    profileID: ctx.profileID,
                    mutationFlushPolicy: .prompt(.previousSession)
                )
                return
            } catch is CancellationError {
                return
            } catch {
                guard !connectionState.isOnline,
                      serverConfig.url == ctx.url,
                      activeProfileID == ctx.profileID,
                      !serverConfig.effectiveForceOfflineMode else { return }
                let kind = TransportErrorClassifier.classify(error)
                if kind == .authFailure {
                    await enterDegradedMode(reason: .authRequired(error.localizedDescription))
                    return
                }
                if kind == .noNetwork {
                    await enterDegradedMode(reason: .noNetwork)
                    return
                }
                if attempt == 1 {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
                let reason = healthTracker.recordProbeFailure(kind: kind, message: error.localizedDescription)
                await enterDegradedMode(reason: reason)
            }
        }
    }

    func connect(
        url: String,
        username: String,
        password: String,
        authMode: AuthMode,
        cacheEnabled: Bool? = nil,
        allowInsecureHTTP: Bool = false,
        profileName: String? = nil,
        profileID: UUID? = nil,
        mutationFlushPolicy: MutationFlushPolicy = .none
    ) async throws {
        let base = try normalize(url: url, allowInsecureHTTP: allowInsecureHTTP)
        let config = SubsonicConfig(
            baseURL: base,
            username: username,
            password: password,
            authMode: authMode
        )
        let request = ConnectionAttemptRequest(
            config: config,
            rawURL: url,
            cacheEnabled: cacheEnabled,
            allowInsecureHTTP: allowInsecureHTTP,
            profileName: profileName,
            profileID: profileID,
            mutationFlushPolicy: mutationFlushPolicy
        )
        try await executeConnection(request)
    }

    func executeConnection(_ request: ConnectionAttemptRequest) async throws {
        let hadActiveSession = client != nil && connectionState.isOnline
        let previousConnectionState = connectionState
        let previousStorageKey = effectiveStorageKey
        let previousProfileID = activeProfileID
        let wasOffline = connectionState.isOfflineSession
        let probeEpoch = prepareProbeEpoch(hadActiveSession: hadActiveSession, wasOffline: wasOffline)
        do {
            let probeClient = SubsonicClient(config: request.config)
            try await probeClient.pingProbe(timeout: 6)
            try Task.checkCancellation()
            guard probeEpoch == activeSessionEpoch else { throw CancellationError() }
            _ = try? await probeClient.getOpenSubsonicExtensions()
            try Task.checkCancellation()
            guard probeEpoch == activeSessionEpoch else { throw CancellationError() }

            let applyEpoch = prepareEpochForApply(
                probeEpoch: probeEpoch,
                config: request.config,
                profileID: request.profileID,
                previous: (
                    hadActiveSession: hadActiveSession,
                    wasOffline: wasOffline,
                    storageKey: previousStorageKey,
                    profileID: previousProfileID
                )
            )
            await applySuccessfulConnection(
                client: probeClient,
                request: request,
                epoch: applyEpoch
            )
        } catch {
            guard probeEpoch == activeSessionEpoch else { throw error }
            restoreStateAfterConnectFailure(
                hadActiveSession: hadActiveSession,
                wasOffline: wasOffline,
                previousState: previousConnectionState
            )
            throw error
        }
    }

    private func restoreStateAfterConnectFailure(
        hadActiveSession: Bool,
        wasOffline: Bool,
        previousState: ConnectionState
    ) {
        guard !hadActiveSession else { return }
        if !wasOffline {
            self.client = nil
            self.navidrome = nil
        }
        if !wasOffline && serverConfig.url.isEmpty {
            updateConnectionState(.unconfigured)
        } else {
            updateConnectionState(previousState)
        }
    }

    private func prepareProbeEpoch(hadActiveSession: Bool, wasOffline: Bool) -> UUID {
        if hadActiveSession || wasOffline { return activeSessionEpoch }
        let epoch = advanceSessionEpoch()
        if !connectionState.isConnecting && !connectionState.isReconnecting {
            updateConnectionState(.connecting(attempt: 1))
        }
        return epoch
    }

    private func prepareEpochForApply(
        probeEpoch: UUID,
        config: SubsonicConfig,
        profileID: UUID?,
        previous: (hadActiveSession: Bool, wasOffline: Bool, storageKey: String, profileID: UUID?)
    ) -> UUID {
        guard previous.hadActiveSession || previous.wasOffline else { return probeEpoch }
        let applyEpoch = advanceSessionEpoch()
        if previous.hadActiveSession {
            let targetKey = ServerProfile.makeStorageKey(url: config.baseURL.absoluteString, username: config.username)
            let isSwitchingProfile = targetKey != previous.storageKey
                || (profileID != nil && profileID != previous.profileID)
            if isSwitchingProfile { teardownActiveSession() }
        }
        return applyEpoch
    }

    private func resolveConnectionProfile(
        rawURL: String,
        config: SubsonicConfig,
        allowInsecureHTTP: Bool,
        profileName: String?,
        profileID: UUID?
    ) -> ServerProfile {
        let storageKey = ServerProfile.makeStorageKey(url: config.baseURL.absoluteString, username: config.username)
        let explicitName = profileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = (explicitName?.isEmpty == false)
            ? explicitName!
            : (config.baseURL.host ?? "Navidrome")

        var profile: ServerProfile
        if let profileID, let idx = serverProfiles.firstIndex(where: { $0.id == profileID }) {
            profile = serverProfiles[idx]
            let credentialsChanged = profile.url != rawURL || profile.username != config.username
            if let explicitName, !explicitName.isEmpty {
                profile.name = explicitName
            }
            profile.url = rawURL
            profile.username = config.username
            profile.authMode = config.authMode
            profile.allowInsecureHTTP = allowInsecureHTTP
            if credentialsChanged {
                profile.storageKey = storageKey
            }
            profile.lastConnectedAt = Date()
            serverProfiles[idx] = profile
        } else if let idx = serverProfiles.firstIndex(where: { $0.storageKey == storageKey }) {
            profile = serverProfiles[idx]
            if let explicitName, !explicitName.isEmpty {
                profile.name = explicitName
            }
            profile.url = rawURL
            profile.username = config.username
            profile.authMode = config.authMode
            profile.allowInsecureHTTP = allowInsecureHTTP
            profile.lastConnectedAt = Date()
            serverProfiles[idx] = profile
        } else {
            profile = ServerProfile(
                id: profileID ?? UUID(),
                name: fallbackName,
                url: rawURL,
                username: config.username,
                authMode: config.authMode,
                allowInsecureHTTP: allowInsecureHTTP,
                storageKey: storageKey,
                lastConnectedAt: Date()
            )
            serverProfiles.append(profile)
        }
        activeProfileID = profile.id
        persistProfiles()
        return profile
    }

    private func applySuccessfulConnection(
        client: SubsonicClient,
        request: ConnectionAttemptRequest,
        epoch: UUID
    ) async {
        guard epoch == activeSessionEpoch else { return }
        stopReconnectLoop()
        healthTracker.reset()

        let config = request.config
        let allowHTTP = request.allowInsecureHTTP || config.baseURL.scheme?.lowercased() == "http"
        var updatedConfig = serverConfig
        updatedConfig.url = request.rawURL
        updatedConfig.username = config.username
        updatedConfig.authMode = config.authMode
        updatedConfig.cacheEnabled = request.cacheEnabled ?? updatedConfig.cacheEnabled
        updatedConfig.allowInsecureHTTP = allowHTTP || request.rawURL.hasPrefix("http://")
        updatedConfig.forceOfflineMode = false

        let profile = resolveConnectionProfile(
            rawURL: request.rawURL,
            config: config,
            allowInsecureHTTP: updatedConfig.allowInsecureHTTP ?? false,
            profileName: request.profileName,
            profileID: request.profileID
        )

        let newCache = CacheManager(rootURL: CacheManager.root(forServer: profile.storageKey))
        serverConfig = updatedConfig
        bindConnectedClients(client: client, config: config, profile: profile, newCache: newCache, epoch: epoch)
        updateConnectionState(.online)
        await setupOfflineRepository(host: profile.storageKey)
        guard epoch == activeSessionEpoch else { return }

        await flushMutationsIfNeeded(policy: request.mutationFlushPolicy)
        guard epoch == activeSessionEpoch else { return }

        configureCoverArt(client: client, cache: newCache)
        CoverArtStore.shared.invalidateFailedKeys()

        await resetLibraryForConnection(newCache: newCache, epoch: epoch)
        guard epoch == activeSessionEpoch else { return }
        await setupConnectionSession(client: client, config: config, profile: profile, newCache: newCache, epoch: epoch)
    }

    private func bindConnectedClients(
        client: SubsonicClient,
        config: SubsonicConfig,
        profile: ServerProfile,
        newCache: CacheManager,
        epoch: UUID
    ) {
        let newNavidrome = NavidromeAPI(
            baseURL: config.baseURL,
            username: config.username,
            password: config.password,
            ssoCredentials: config.ssoCredentials,
            cookieJar: client.cookieJar
        )
        self.client = client
        self.navidrome = newNavidrome
        self.cache = newCache
        attachCacheEvictionHook(to: newCache)
        client.setOnSSOCredentialsUpdated { [weak self] updatedCredentials in
            Task { @MainActor [weak self] in
                self?.persistUpdatedSSOCredentials(updatedCredentials, profile: profile, epoch: epoch)
            }
        }
        player.cookieHeaderProvider = { [weak client] url in
            client?.cookieHeader(for: url)
        }
        player.onRemoteStreamError = { [weak self] failedURL in
            Task { @MainActor [weak self] in
                await self?.probeAuthAfterRemoteStreamFailure(url: failedURL)
            }
        }
        attachHealthHooks(to: client, navidrome: newNavidrome)
    }

    private func flushMutationsIfNeeded(policy: MutationFlushPolicy) async {
        switch policy {
        case .none:
            break
        case .silent:
            await flushOfflineMutations(promptUser: false)
        case .prompt(let context):
            await flushOfflineMutations(promptUser: true, context: context)
        }
    }

    private func setupConnectionSession(
        client: SubsonicClient,
        config: SubsonicConfig,
        profile: ServerProfile,
        newCache: CacheManager,
        epoch: UUID
    ) async {
        guard epoch == activeSessionEpoch else { return }
        loadFollowedPlaylists()
        resetCacheState()
        await seedCachedStreamKeys()
        guard epoch == activeSessionEpoch else { return }
        await restoreOfflineCatalog()
        guard epoch == activeSessionEpoch else { return }
        await applyCacheLimits()
        guard epoch == activeSessionEpoch else { return }
        persist()
        persistSessionCredentials(profile: profile, config: config)
        if queuePersistenceEnabled {
            await restoreQueueFromServer()
            guard epoch == activeSessionEpoch else { return }
        }
        sessionGeneration += 1
        warmupTask = Task(priority: .utility) { [weak self] in
            await self?.warmupLibrary()
        }
        Task { await self.checkServerScanStatus() }
        if !isProcessingDownloadQueue,
           activeDownloadTasks.contains(where: { $0.state == .waitingForNetwork || $0.state == .queued }) {
            processDownloadQueue()
        }
    }

    private func persistSessionCredentials(profile: ServerProfile, config: SubsonicConfig) {
        if config.authMode == .sso {
            if let sso = config.ssoCredentials {
                saveSSOCredentials(sso, profile: profile)
            }
            cachedKeychainAccount = nil
            cachedKeychainPassword = nil
            didReadKeychainPassword = false
            return
        }
        let password = config.password
        if !didReadKeychainPassword
            || cachedKeychainAccount != profile.keychainAccount
            || cachedKeychainPassword != password {
            try? KeychainStore.save(password: password, account: profile.keychainAccount)
        }
        cachedKeychainAccount = profile.keychainAccount
        cachedKeychainPassword = password
        didReadKeychainPassword = true
    }

    private func resetLibraryForConnection(newCache: CacheManager, epoch: UUID) async {
        guard epoch == activeSessionEpoch else { return }
        cancelPlaylistLoads()
        library = LibraryCache()
        withMutation(keyPath: \.starOverrides) { starOverrides = [:] }
        withMutation(keyPath: \.ratingOverrides) { ratingOverrides = [:] }
        availableGenres = []
        self.cache = newCache
        await restoreLibraryFromDiskCache()
    }

    func disconnect() {
        advanceSessionEpoch()
        stopReconnectLoop()
        teardownActiveSession()
        serverConfig.url = ""
        serverConfig.username = ""
        serverConfig.serverName = ""
        serverConfig.forceOfflineMode = false
        activeProfileID = nil
        updateConnectionState(.unconfigured)
        persistProfiles()
        persist()
    }

    var hasSuppressedWarnings: Bool {
        serverConfig.effectiveSuppressOfflinePrompts
            || serverConfig.effectiveSuppressOfflineActionWarning
            || serverConfig.effectiveSuppressServerScanWarning
            || duplicatePlaylistAction != .ask
    }

    func resetSuppressedWarnings() {
        serverConfig.suppressOfflinePrompts = nil
        serverConfig.suppressPendingMutations = nil
        serverConfig.suppressOfflineActionWarning = nil
        serverConfig.suppressServerScanWarning = nil
        duplicatePlaylistAction = .ask
        persist()
    }

    func normalizedServerURL(from rawString: String, allowInsecureHTTP: Bool = false) throws -> URL {
        try normalize(url: rawString, allowInsecureHTTP: allowInsecureHTTP)
    }

    private func normalize(url rawString: String, allowInsecureHTTP: Bool = false) throws -> URL {
        var string = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        while string.hasSuffix("/") { string.removeLast() }
        let isExplicit = string.hasPrefix("http://") || string.hasPrefix("https://")
        if !isExplicit {
            string = "https://" + string
        }
        guard let url = URL(string: string),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            throw SubsonicError.invalidURL
        }
        if scheme == "http" && !allowInsecureHTTP && !isExplicit {
            throw SubsonicError.insecureConnection
        }
        return url
    }
}
