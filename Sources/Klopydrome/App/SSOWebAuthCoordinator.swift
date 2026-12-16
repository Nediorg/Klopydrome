import AppKit
import NavidromeClient
import SwiftUI
import WebKit

@MainActor
enum SSOWebDataStoreManager {
    static func store(for profileID: UUID) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: profileID)
    }

    static func removeStore(for profileID: UUID) async {
        try? await WKWebsiteDataStore.remove(forIdentifier: profileID)
    }

    static func clearWebsiteData(for profileID: UUID) async {
        let dataStore = store(for: profileID)
        await dataStore.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        )
    }
}

extension SSOWebAuthSheet {
    struct PopupSession: Identifiable {
        let id = UUID()
        let webView: WKWebView
        let initialURL: URL?

        var host: String? { webView.url?.host ?? initialURL?.host }
        var isSecure: Bool {
            (webView.url ?? initialURL)?.scheme?.lowercased() == "https"
        }
    }

    private struct CapturedAuthPayload: Decodable {
        let username: String
        let jwtToken: String
        let subsonicToken: String
        let subsonicSalt: String
    }

    @MainActor
    final class Coordinator: NSObject, ObservableObject {
        @Published var isLoading = true
        @Published var estimatedProgress: Double = 0
        @Published var hasCommittedNavigation = false
        @Published var currentURL: URL?
        @Published var canGoBack = false
        @Published var isFinishing = false
        @Published var errorMessage: String?
        @Published var popupWebView: PopupSession?

        let webView: WKWebView
        var onSuccessDismiss: (() -> Void)?

        let serverURL: URL
        private let profileID: UUID
        private let dataStore: WKWebsiteDataStore
        private let onAuthenticated: @MainActor (SSOSessionCredentials) async throws -> Void

        private var observations: [NSKeyValueObservation] = []
        private var pollTask: Task<Void, Never>?
        private var finishTask: Task<Void, Never>?
        private var didStart = false
        private var didAuthenticate = false

        var displayedHost: String {
            currentURL?.host ?? serverURL.host ?? serverURL.absoluteString
        }

        var isCurrentPageSecure: Bool {
            (currentURL ?? serverURL).scheme?.lowercased() == "https"
        }

        init(
            serverURL: URL,
            profileID: UUID,
            onAuthenticated: @escaping @MainActor (SSOSessionCredentials) async throws -> Void
        ) {
            self.serverURL = serverURL
            self.profileID = profileID
            let dataStore = SSOWebDataStoreManager.store(for: profileID)
            self.dataStore = dataStore
            self.onAuthenticated = onAuthenticated

            let config = WKWebViewConfiguration()
            config.websiteDataStore = dataStore
            config.preferences.javaScriptCanOpenWindowsAutomatically = true
            config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"

            let view = WKWebView(frame: .zero, configuration: config)
            view.underPageBackgroundColor = .windowBackgroundColor
            #if DEBUG
            view.isInspectable = true
            #endif
            self.webView = view
            super.init()

            view.navigationDelegate = self
            view.uiDelegate = self
            attachObservers(to: view)
        }

        private func attachObservers(to view: WKWebView) {
            observations = [
                view.observe(\.isLoading, options: [.initial, .new]) { [weak self] web, _ in
                    Task { @MainActor [weak self] in self?.isLoading = web.isLoading }
                },
                view.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] web, _ in
                    Task { @MainActor [weak self] in self?.estimatedProgress = web.estimatedProgress }
                },
                view.observe(\.url, options: [.initial, .new]) { [weak self] web, _ in
                    Task { @MainActor [weak self] in self?.currentURL = web.url }
                },
                view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] web, _ in
                    Task { @MainActor [weak self] in self?.canGoBack = web.canGoBack }
                }
            ]
        }

        func start() {
            guard !didStart else { return }
            didStart = true
            loadServerEntry()
        }

        func goBack() {
            guard webView.canGoBack else { return }
            errorMessage = nil
            webView.goBack()
        }

        func stopLoading() {
            webView.stopLoading()
        }

        func reload() {
            errorMessage = nil
            isFinishing = false
            finishTask?.cancel()
            pollTask?.cancel()
            if webView.url != nil {
                webView.reload()
            } else {
                loadServerEntry()
            }
        }

        func clearSiteDataAndReload() async {
            finishTask?.cancel()
            pollTask?.cancel()
            errorMessage = nil
            isFinishing = false
            hasCommittedNavigation = false
            await SSOWebDataStoreManager.clearWebsiteData(for: profileID)
            loadServerEntry()
        }

        func teardown(deleteStoreIfIncomplete: Bool) {
            pollTask?.cancel()
            pollTask = nil
            finishTask?.cancel()
            finishTask = nil
            observations.forEach { $0.invalidate() }
            observations.removeAll()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.stopLoading()
            if deleteStoreIfIncomplete && !didAuthenticate {
                let idToRemove = profileID
                Task { await SSOWebDataStoreManager.removeStore(for: idToRemove) }
            }
        }

        private func loadServerEntry() {
            webView.load(URLRequest(url: serverURL))
        }

        fileprivate func handleNavigationError(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
            errorMessage = error.localizedDescription
        }

        fileprivate func scheduleCredentialInspection(for url: URL?) {
            guard !didAuthenticate, !isFinishing, let url,
                  Self.matchesTargetOrigin(url, target: serverURL) else {
                return
            }
            pollTask?.cancel()
            pollTask = Task { @MainActor [weak self] in
                guard let self else { return }
                for attempt in 0..<16 {
                    if Task.isCancelled || self.didAuthenticate || self.isFinishing { return }
                    if let payload = await self.evaluateNavidromeCredentials() {
                        let hasSubsonic = !payload.subsonicToken.isEmpty && !payload.subsonicSalt.isEmpty
                        let allowTokenFallback = attempt >= 6 && !payload.jwtToken.isEmpty
                        if !payload.username.isEmpty && (hasSubsonic || allowTokenFallback) {
                            await self.finalizeCapture(payload)
                            return
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }

        private func finalizeCapture(_ payload: CapturedAuthPayload) async {
            guard !didAuthenticate, !isFinishing else { return }
            isFinishing = true
            errorMessage = nil
            popupWebView = nil

            let httpCookies = await dataStore.httpCookieStore.allCookies()
            let ssoCookies = SSOCookie.relevantCookies(from: httpCookies, for: serverURL)
            let credentials = SSOSessionCredentials(
                username: payload.username,
                jwtToken: payload.jwtToken.isEmpty ? nil : payload.jwtToken,
                subsonicToken: payload.subsonicToken,
                subsonicSalt: payload.subsonicSalt,
                cookies: ssoCookies
            )

            finishTask?.cancel()
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.onAuthenticated(credentials)
                    guard !Task.isCancelled else { return }
                    self.didAuthenticate = true
                    self.isFinishing = false
                    self.onSuccessDismiss?()
                } catch is CancellationError {
                    self.isFinishing = false
                } catch {
                    self.isFinishing = false
                    self.errorMessage = error.localizedDescription
                }
            }
            finishTask = task
            await task.value
        }

        private func evaluateNavidromeCredentials() async -> CapturedAuthPayload? {
            let script = """
            (() => {
              try {
                const result = { username: "", jwtToken: "", subsonicToken: "", subsonicSalt: "" };
                const rawConfigAuth = window.__APP_CONFIG__ && window.__APP_CONFIG__.auth;
                let appAuth = null;
                if (typeof rawConfigAuth === "string" && rawConfigAuth.trim().startsWith("{")) {
                  appAuth = JSON.parse(rawConfigAuth);
                } else if (rawConfigAuth && typeof rawConfigAuth === "object") {
                  appAuth = rawConfigAuth;
                }
                if (appAuth) {
                  if (typeof appAuth.username === "string") result.username = appAuth.username;
                  if (typeof appAuth.token === "string") result.jwtToken = appAuth.token;
                  if (typeof appAuth.subsonicToken === "string") result.subsonicToken = appAuth.subsonicToken;
                  if (typeof appAuth.subsonicSalt === "string") result.subsonicSalt = appAuth.subsonicSalt;
                }
                const ls = window.localStorage;
                if (ls) {
                  if (!result.username) result.username = ls.getItem("username") || "";
                  if (!result.jwtToken) result.jwtToken = ls.getItem("token") || "";
                  if (!result.subsonicToken) result.subsonicToken = ls.getItem("subsonic-token") || ls.getItem("subsonicToken") || "";
                  if (!result.subsonicSalt) result.subsonicSalt = ls.getItem("subsonic-salt") || ls.getItem("subsonicSalt") || "";
                }
                return JSON.stringify(result);
              } catch (_) {
                return "";
              }
            })()
            """
            guard let raw = try? await webView.evaluateJavaScript(script) as? String,
                  !raw.isEmpty,
                  let data = raw.data(using: .utf8) else {
                return nil
            }
            return try? JSONDecoder().decode(CapturedAuthPayload.self, from: data)
        }

        static func matchesTargetOrigin(_ currentURL: URL, target: URL) -> Bool {
            guard let curScheme = currentURL.scheme?.lowercased(),
                  let tgtScheme = target.scheme?.lowercased(),
                  curScheme == tgtScheme,
                  let curHost = currentURL.host?.lowercased(),
                  let tgtHost = target.host?.lowercased(),
                  curHost == tgtHost else {
                return false
            }
            let curPort = currentURL.port ?? (curScheme == "https" ? 443 : 80)
            let tgtPort = target.port ?? (tgtScheme == "https" ? 443 : 80)
            guard curPort == tgtPort else { return false }

            let targetPath = target.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !targetPath.isEmpty else { return true }
            let currentPath = currentURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return currentPath == targetPath || currentPath.hasPrefix("\(targetPath)/")
        }
    }
}

extension SSOWebAuthSheet.Coordinator: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === self.webView {
            hasCommittedNavigation = true
            errorMessage = nil
        }
        scheduleCredentialInspection(for: webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === self.webView {
            hasCommittedNavigation = true
        }
        scheduleCredentialInspection(for: webView.url)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView {
            hasCommittedNavigation = true
        }
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView {
            hasCommittedNavigation = true
        }
        handleNavigationError(error)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let popup = WKWebView(frame: .zero, configuration: configuration)
        popup.underPageBackgroundColor = .windowBackgroundColor
        popup.uiDelegate = self
        popup.navigationDelegate = self
        popupWebView = SSOWebAuthSheet.PopupSession(webView: popup, initialURL: navigationAction.request.url)
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        if webView === popupWebView?.webView {
            popupWebView = nil
            scheduleCredentialInspection(for: self.webView.url)
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK".localized)
        _ = alert.runModal()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK".localized)
        alert.addButton(withTitle: "Cancel".localized)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
