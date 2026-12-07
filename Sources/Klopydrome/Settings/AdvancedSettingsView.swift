import AppKit
import SwiftUI

struct AdvancedSettingsView: View {
    @Environment(AppState.self) private var app

    private var isDiscordPresenceEnabled: Bool {
        app.serverConfig.effectiveDiscordRichPresenceEnabled
    }

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Show current track in Discord".localized,
                    isOn: Bindable(app).serverConfig.discordRichPresenceEnabled.orFalse
                )
                Toggle(
                    "Show paused track in Discord".localized,
                    isOn: Bindable(app).serverConfig.discordShowPaused.orTrue
                )
                .disabled(!isDiscordPresenceEnabled)
                TextField(
                    "Discord Application ID",
                    text: Bindable(app).serverConfig.discordApplicationID.orEmpty,
                    prompt: Text("123456789012345678")
                )
                .textContentType(.none)
                DiscordStatusRow()
            } header: {
                Text("Discord Rich Presence".localized)
            } footer: {
                Text("Enter the Client ID of your application from the Discord Developer Portal.".localized)
            }

            DebugSettingsSection()
        }
        .formStyle(.grouped)
        .padding()
        .onChange(of: app.serverConfig) { _, _ in
            app.persist()
            app.refreshDiscordRichPresence()
        }
    }
}

private struct DebugSettingsSection: View {
    @Environment(AppState.self) private var app
    @AppStorage("debugShowPlayerState") private var debugShowPlayerState = false
    @State private var copiedDiagnostics = false
    @State private var copyFeedbackTask: Task<Void, Never>?

    var body: some View {
        Section("Debug".localized) {
            Toggle("Developer Mode".localized, isOn: $debugShowPlayerState)

            HStack {
                Button("Copy Diagnostics".localized) {
                    copyFeedbackTask?.cancel()
                    copyFeedbackTask = Task {
                        let report = await DiagnosticsReport.build(from: app)
                        guard !Task.isCancelled else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                        copiedDiagnostics = true
                        try? await Task.sleep(for: .seconds(2))
                        guard !Task.isCancelled else { return }
                        copiedDiagnostics = false
                    }
                }
                if copiedDiagnostics {
                    Text("Copied".localized)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onDisappear {
            copyFeedbackTask?.cancel()
            copyFeedbackTask = nil
        }
    }
}

private struct DiscordStatusRow: View {
    @Environment(AppState.self) private var app

    var body: some View {
        LabeledContent("Status".localized) {
            Text(app.discordConnectionStatus.label.localized)
                .foregroundStyle(statusColor)
        }
    }

    private var statusColor: Color {
        switch app.discordConnectionStatus {
        case .connected: return .green
        case .idle: return .secondary
        default: return .red
        }
    }
}
