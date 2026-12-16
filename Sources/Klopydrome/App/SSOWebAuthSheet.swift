import AppKit
import NavidromeClient
import SwiftUI
import WebKit

struct SSOWebAuthSheet: View {
    @Environment(\.dismiss) private var dismiss

    let serverURL: URL
    let profileID: UUID
    var deleteStoreOnCancel: Bool = false
    let onAuthenticated: @MainActor (SSOSessionCredentials) async throws -> Void

    @StateObject private var coordinator: Coordinator

    init(
        serverURL: URL,
        profileID: UUID,
        deleteStoreOnCancel: Bool = false,
        onAuthenticated: @escaping @MainActor (SSOSessionCredentials) async throws -> Void
    ) {
        self.serverURL = serverURL
        self.profileID = profileID
        self.deleteStoreOnCancel = deleteStoreOnCancel
        self.onAuthenticated = onAuthenticated
        _coordinator = StateObject(
            wrappedValue: Coordinator(
                serverURL: serverURL,
                profileID: profileID,
                onAuthenticated: onAuthenticated
            )
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()

            ZStack(alignment: .top) {
                Color(nsColor: .windowBackgroundColor)

                WebViewContainer(webView: coordinator.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(coordinator.hasCommittedNavigation ? 1 : 0)

                if !coordinator.hasCommittedNavigation && coordinator.errorMessage == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if coordinator.isLoading && !coordinator.isFinishing {
                    GeometryReader { proxy in
                        Rectangle()
                            .fill(AMColor.accent)
                            .frame(width: max(proxy.size.width * coordinator.estimatedProgress, 12), height: 2)
                            .animation(.easeOut(duration: 0.18), value: coordinator.estimatedProgress)
                    }
                    .frame(height: 2)
                    .allowsHitTesting(false)
                }
            }

            if let errorMessage = coordinator.errorMessage {
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                    Spacer()
                    Button("Reload".localized) {
                        coordinator.reload()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.windowBackground)
            }
        }
        .frame(minWidth: 480, idealWidth: 560, maxWidth: 820, minHeight: 500, idealHeight: 660, maxHeight: 820)
        .sheet(item: $coordinator.popupWebView) { popup in
            SSOPopupSheet(popup: popup) {
                coordinator.popupWebView = nil
            }
        }
        .overlay {
            if coordinator.isFinishing {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                ZStack {
                    Color.black.opacity(0.25)
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Connecting…".localized)
                            .font(AMFont.rowTitle)
                            .foregroundStyle(.primary)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: shape)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    }
                }
            }
        }
        .onAppear {
            coordinator.onSuccessDismiss = {
                dismiss()
            }
            coordinator.start()
        }
        .onDisappear {
            coordinator.teardown(deleteStoreIfIncomplete: deleteStoreOnCancel)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                coordinator.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!coordinator.canGoBack || coordinator.isFinishing)
            .help("Back".localized)
            .accessibilityLabel("Back".localized)

            Button {
                coordinator.isLoading ? coordinator.stopLoading() : coordinator.reload()
            } label: {
                Image(systemName: coordinator.isLoading ? "xmark" : "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(coordinator.isFinishing)
            .help((coordinator.isLoading ? "Stop" : "Reload").localized)
            .accessibilityLabel((coordinator.isLoading ? "Stop" : "Reload").localized)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Image(systemName: coordinator.isCurrentPageSecure ? "lock.fill" : "lock.open")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(coordinator.isCurrentPageSecure ? Color.secondary : Color.orange)
                Text(coordinator.displayedHost)
                    .font(AMFont.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Menu {
                Button("Clear Site Data".localized, role: .destructive) {
                    Task { await coordinator.clearSiteDataAndReload() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(coordinator.isFinishing)

            Button("Cancel".localized, role: .cancel) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct SSOPopupSheet: View {
    let popup: SSOWebAuthSheet.PopupSession
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: popup.isSecure ? "lock.fill" : "lock.open")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(popup.isSecure ? Color.secondary : Color.orange)
                Text(popup.host ?? "SSO Sign-In".localized)
                    .font(AMFont.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Cancel".localized, role: .cancel, action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ZStack {
                Color(nsColor: .windowBackgroundColor)
                WebViewContainer(webView: popup.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 440, idealWidth: 500, minHeight: 480, idealHeight: 600)
    }
}

struct WebViewContainer: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView {
        webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
