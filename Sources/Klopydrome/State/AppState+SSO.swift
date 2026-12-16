import Foundation
import NavidromeClient

enum SavedServerCredentials {
    case password(username: String, password: String, authMode: AuthMode)
    case sso(SSOSessionCredentials)
}

struct SSOReauthTarget: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let profileName: String?
    let profileID: UUID
    let allowInsecureHTTP: Bool
}

struct ConnectionAttemptRequest {
    let config: SubsonicConfig
    let rawURL: String
    let cacheEnabled: Bool?
    let allowInsecureHTTP: Bool
    let profileName: String?
    let profileID: UUID?
    let mutationFlushPolicy: MutationFlushPolicy
}

extension AppState {
    func connectWithSSO(
        url: String,
        credentials: SSOSessionCredentials,
        cacheEnabled: Bool? = nil,
        allowInsecureHTTP: Bool = false,
        profileName: String? = nil,
        profileID: UUID? = nil,
        mutationFlushPolicy: MutationFlushPolicy = .none
    ) async throws {
        let base = try normalizedServerURL(from: url, allowInsecureHTTP: allowInsecureHTTP)
        let config = SubsonicConfig(
            baseURL: base,
            username: credentials.username,
            password: "",
            authMode: .sso,
            ssoCredentials: credentials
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

    func connect(
        url: String,
        credentials: SavedServerCredentials,
        cacheEnabled: Bool? = nil,
        allowInsecureHTTP: Bool = false,
        profileName: String? = nil,
        profileID: UUID? = nil,
        mutationFlushPolicy: MutationFlushPolicy = .none
    ) async throws {
        switch credentials {
        case .password(let username, let password, let authMode):
            try await connect(
                url: url,
                username: username,
                password: password,
                authMode: authMode,
                cacheEnabled: cacheEnabled,
                allowInsecureHTTP: allowInsecureHTTP,
                profileName: profileName,
                profileID: profileID,
                mutationFlushPolicy: mutationFlushPolicy
            )
        case .sso(let sso):
            try await connectWithSSO(
                url: url,
                credentials: sso,
                cacheEnabled: cacheEnabled,
                allowInsecureHTTP: allowInsecureHTTP,
                profileName: profileName,
                profileID: profileID,
                mutationFlushPolicy: mutationFlushPolicy
            )
        }
    }

    func makeSubsonicConfig(
        url rawURL: String,
        credentials: SavedServerCredentials,
        allowInsecureHTTP: Bool
    ) throws -> SubsonicConfig {
        let base = try normalizedServerURL(from: rawURL, allowInsecureHTTP: allowInsecureHTTP)
        switch credentials {
        case .password(let username, let password, let authMode):
            return SubsonicConfig(baseURL: base, username: username, password: password, authMode: authMode)
        case .sso(let sso):
            return SubsonicConfig(
                baseURL: base,
                username: sso.username,
                password: "",
                authMode: .sso,
                ssoCredentials: sso
            )
        }
    }

    func saveSSOCredentials(_ credentials: SSOSessionCredentials, profile: ServerProfile) {
        guard let data = try? JSONEncoder().encode(credentials),
              let jsonString = String(data: data, encoding: .utf8) else {
            return
        }
        try? KeychainStore.save(password: jsonString, account: profile.ssoKeychainAccount)
    }

    func persistUpdatedSSOCredentials(
        _ credentials: SSOSessionCredentials,
        profile: ServerProfile,
        epoch: UUID
    ) {
        guard epoch == activeSessionEpoch,
              serverConfig.authMode == .sso,
              activeProfileID == profile.id else {
            return
        }
        saveSSOCredentials(credentials, profile: profile)
    }

    func signInForAuthFailure() {
        if serverConfig.authMode == .sso,
           let url = try? normalizedServerURL(
            from: serverConfig.url,
            allowInsecureHTTP: resolvedAllowInsecureHTTP
           ) {
            let profileID = activeProfileID ?? UUID()
            ssoReauthTarget = SSOReauthTarget(
                id: profileID,
                url: url,
                profileName: activeProfile?.name,
                profileID: profileID,
                allowInsecureHTTP: resolvedAllowInsecureHTTP
            )
            return
        }
        isAddingServer = true
    }

    func probeAuthAfterRemoteStreamFailure(url: URL) async {
        guard serverConfig.authMode == .sso,
              !connectionState.isOfflineSession,
              let client,
              url.host?.lowercased() == client.config.baseURL.host?.lowercased() else {
            return
        }
        _ = try? await client.pingProbe(timeout: 5)
    }
}
