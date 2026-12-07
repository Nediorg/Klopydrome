import Foundation
import NavidromeClient

extension Notification.Name {
    static let foregroundRefreshRequested = Notification.Name("ForegroundRefreshRequested")
}

extension AppState {
    var resolvedAllowInsecureHTTP: Bool {
        if let profileFlag = activeProfile?.allowInsecureHTTP {
            return profileFlag
        }
        if let configFlag = serverConfig.allowInsecureHTTP {
            return configFlag
        }
        return serverConfig.url.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("http://")
    }

    var canAutoReconnect: Bool {
        guard !serverConfig.url.isEmpty else { return false }
        guard serverConfig.effectiveAutoReconnectEnabled else { return false }
        guard !serverConfig.effectiveForceOfflineMode else { return false }
        switch connectionState {
        case .degraded(let reason, _, _):
            return !reason.isAuthFailure
        case .reconnecting(let previousReason):
            return !previousReason.isAuthFailure
        case .unconfigured, .manualOffline, .online, .connecting:
            return false
        }
    }

    func updateConnectionState(_ newState: ConnectionState) {
        connectionState = newState
        circuitGate.setOpen(!newState.isOnline)
    }

    func attachHealthHooks(to client: SubsonicClient, navidrome: NavidromeAPI?) {
        let gate = circuitGate
        let epoch = activeSessionEpoch
        let isOpen: @Sendable () -> Bool = { gate.isOpen }
        let onEvent: @Sendable (TransportHealthEvent) -> Void = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionEpoch == epoch else { return }
                self.handleTransportHealthEvent(event)
            }
        }
        client.isCircuitOpen = isOpen
        client.onHealthEvent = onEvent
        navidrome?.isCircuitOpen = isOpen
        navidrome?.onHealthEvent = onEvent
    }

    func handleTransportHealthEvent(_ event: TransportHealthEvent) {
        let decision = healthTracker.record(event, currentState: connectionState)
        switch decision {
        case .remain:
            return
        case .markOnline:
            guard NetworkMonitor.shared.isPathSatisfied else { return }
            let epoch = activeSessionEpoch
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionEpoch == epoch else { return }
                _ = await self.triggerImmediateProbe(silent: true)
            }
        case .tripDegraded(let reason):
            guard !connectionState.isOfflineSession else { return }
            let epoch = activeSessionEpoch
            Task { @MainActor [weak self] in
                guard let self, self.activeSessionEpoch == epoch else { return }
                await self.enterDegradedMode(reason: reason)
            }
        }
    }

    func handleConnectivityLost() async {
        guard !serverConfig.url.isEmpty else { return }
        guard connectionState != .manualOffline, connectionState != .unconfigured else { return }
        await enterDegradedMode(reason: .noNetwork)
    }

    func handleNetworkPathChanged() async {
        guard canAutoReconnect else { return }
        healthTracker.reset()
        _ = await triggerImmediateProbe(silent: true)
    }

    func enterDegradedMode(reason: OfflineReason) async {
        guard !serverConfig.url.isEmpty else {
            updateConnectionState(.unconfigured)
            return
        }
        if serverConfig.effectiveForceOfflineMode {
            return
        }

        if !connectionState.isOfflineSession {
            suspendSessionTasks(stopReconnect: false, clearPlaylistStates: false)
        }
        pauseDownloadWorkerForOffline()

        let failures = max(1, healthTracker.consecutiveProbeFailures)
        let retryAt: Date? = (!reason.isAuthFailure && serverConfig.effectiveAutoReconnectEnabled)
            ? Date().addingTimeInterval(ServerHealthTracker.backoffDelay(
                attempt: failures,
                isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
            ))
            : nil

        updateConnectionState(.degraded(reason: reason, nextRetryAt: retryAt, consecutiveFailures: failures))

        await hydrateOfflineStoreIfNeeded(preserveExistingLibrary: !library.homeShelves.isEmpty || !library.albums.isEmpty)
        configureCoverArt(client: client, cache: cache)

        if canAutoReconnect {
            scheduleReconnectLoop()
        } else {
            stopReconnectLoop()
        }
    }

    func scheduleReconnectLoop() {
        stopReconnectLoop()
        guard canAutoReconnect else { return }
        reconnectLoopTask = Task { @MainActor [weak self] in
            await self?.runReconnectLoop()
        }
    }

    func stopReconnectLoop() {
        reconnectLoopTask?.cancel()
        reconnectLoopTask = nil
    }

    @discardableResult
    func triggerImmediateProbe(silent: Bool = true) async -> Bool {
        stopReconnectLoop()
        let recovered = await reconnect(silent: silent)
        if !recovered && canAutoReconnect {
            scheduleReconnectLoop()
        }
        return recovered
    }

    private func runReconnectLoop() async {
        var attempt = max(1, healthTracker.consecutiveProbeFailures)
        while !Task.isCancelled {
            guard canAutoReconnect else { return }
            let delay = ServerHealthTracker.backoffDelay(
                attempt: attempt,
                isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
            if case .degraded(let reason, _, let failures) = connectionState {
                updateConnectionState(.degraded(
                    reason: reason,
                    nextRetryAt: Date().addingTimeInterval(delay),
                    consecutiveFailures: failures
                ))
            }
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled || !canAutoReconnect { return }
            if !NetworkMonitor.shared.isPathSatisfied {
                attempt += 1
                continue
            }
            let recovered = await reconnect(silent: true)
            if recovered { return }
            attempt += 1
        }
    }

    func pauseDownloadWorkerForOffline() {
        activeDownloadWorkerID = nil
        downloadWorkerTask?.cancel()
        downloadWorkerTask = nil
        isProcessingDownloadQueue = false
        for index in activeDownloadTasks.indices where activeDownloadTasks[index].state == .active {
            activeDownloadTasks[index].state = .waitingForNetwork
        }
    }

    func handleForegroundActivation() async {
        guard !isLaunching else { return }
        let now = Date()

        if connectionState.isOfflineSession {
            guard canAutoReconnect else { return }
            guard now.timeIntervalSince(lastForegroundProbe) > 3 else { return }
            lastForegroundProbe = now
            _ = await triggerImmediateProbe(silent: true)
            return
        }

        guard connectionState.isOnline else { return }
        guard now.timeIntervalSince(lastForegroundRefresh) > 30 else { return }
        lastForegroundRefresh = now
        CoverArtStore.shared.invalidateFailedKeys()
        NotificationCenter.default.post(name: .foregroundRefreshRequested, object: nil)
    }

    @discardableResult
    func reconnect(
        silent: Bool = false,
        promptMutations: Bool = true,
        mutationFlushPolicy: MutationFlushPolicy? = nil
    ) async -> Bool {
        guard !isReconnecting, !isConnecting, !isSwitchingServer else { return false }
        guard !serverConfig.url.isEmpty else { return false }
        if serverConfig.effectiveForceOfflineMode { return false }

        guard let password = passwordForLoginPrefill() else {
            await enterDegradedMode(reason: .authRequired("Password required.".localized))
            return false
        }

        let capturedURL = serverConfig.url
        let capturedProfileID = activeProfileID
        let previousReason = connectionState.offlineReason ?? .serverUnreachable(nil)
        updateConnectionState(.reconnecting(previousReason: previousReason))

        let flushPolicy: MutationFlushPolicy = mutationFlushPolicy
            ?? (promptMutations ? (silent ? .silent : .prompt(.offlineDisabled)) : .none)

        do {
            try await self.connect(
                url: self.serverConfig.url,
                username: self.serverConfig.username,
                password: password,
                authMode: self.serverConfig.authMode,
                allowInsecureHTTP: resolvedAllowInsecureHTTP,
                profileName: activeProfile?.name,
                profileID: activeProfileID,
                mutationFlushPolicy: flushPolicy
            )
            NotificationCenter.default.post(name: .foregroundRefreshRequested, object: nil)
            return true
        } catch {
            if error is CancellationError
                || isSwitchingServer
                || serverConfig.effectiveForceOfflineMode
                || serverConfig.url != capturedURL
                || activeProfileID != capturedProfileID {
                return false
            }
            let kind = TransportErrorClassifier.classify(error)
            let reason = healthTracker.recordProbeFailure(
                kind: kind,
                message: silent ? nil : error.localizedDescription
            )
            await enterDegradedMode(reason: reason)
            return false
        }
    }

    func handleNetworkRestored() async {
        guard !serverConfig.url.isEmpty, !serverConfig.effectiveForceOfflineMode else { return }

        if connectionState.isOfflineSession {
            guard canAutoReconnect else { return }
            healthTracker.reset()
            _ = await triggerImmediateProbe(silent: true)
            return
        }

        if let client {
            let epoch = activeSessionEpoch
            do {
                try await client.pingProbe(timeout: 5)
                guard epoch == activeSessionEpoch else { return }
                _ = healthTracker.record(.success, currentState: connectionState)
                CoverArtStore.shared.invalidateFailedKeys()
                NotificationCenter.default.post(name: .foregroundRefreshRequested, object: nil)
                await flushOfflineMutations(promptUser: false)
                guard epoch == activeSessionEpoch else { return }
                if !isProcessingDownloadQueue,
                   activeDownloadTasks.contains(where: { $0.state == .waitingForNetwork || $0.state == .queued }) {
                    processDownloadQueue()
                }
            } catch {
                guard epoch == activeSessionEpoch else { return }
                let kind = TransportErrorClassifier.classify(error)
                let reason = healthTracker.recordProbeFailure(kind: kind, message: error.localizedDescription)
                await enterDegradedMode(reason: reason)
            }
        } else if serverConfig.effectiveAutoReconnectEnabled {
            _ = await triggerImmediateProbe(silent: true)
        }
    }

    func setWorkOffline(_ offline: Bool) async {
        if offline {
            serverConfig.forceOfflineMode = true
            persist()
            await enterManualOfflineMode()
            return
        }

        let store = ensureOfflineMutationStore()
        let mutations = await store?.currentMutations() ?? OfflineMutations()
        if !mutations.isEmpty && !serverConfig.effectiveSuppressOfflinePrompts {
            let choice = promptPendingMutationsConfirmation(
                mutations: mutations,
                context: .offlineDisabled
            )
            serverConfig.forceOfflineMode = false
            persist()
            switch choice {
            case .apply:
                _ = await reconnect(silent: false, promptMutations: false, mutationFlushPolicy: .silent)
            case .discard:
                guard await canReachCurrentServer() else {
                    await enterDegradedMode(reason: .serverUnreachable(nil))
                    return
                }
                await discardPendingMutations(store: store, mutations: mutations)
                _ = await reconnect(silent: false, promptMutations: false)
            }
        } else {
            serverConfig.forceOfflineMode = false
            persist()
            _ = await reconnect(silent: false)
        }
    }

    private func canReachCurrentServer() async -> Bool {
        guard let password = passwordForLoginPrefill(),
              let base = try? normalizedServerURL(
                from: serverConfig.url,
                allowInsecureHTTP: resolvedAllowInsecureHTTP
              ) else {
            return false
        }
        let probe = SubsonicClient(config: SubsonicConfig(
            baseURL: base,
            username: serverConfig.username,
            password: password,
            authMode: serverConfig.authMode
        ))
        return (try? await probe.pingProbe(timeout: 5)) != nil
    }
}
