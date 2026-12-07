import AppKit
import NavidromeClient
import SwiftUI

struct ServerDraft: Equatable {
    var name: String = ""
    var urlString: String = ""
    var username: String = ""
    var password: String = ""

    var normalizedURL: URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: withScheme),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else {
            return nil
        }
        return url
    }

    var isValid: Bool {
        normalizedURL != nil &&
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !password.isEmpty
    }
}

struct ServerConnectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var app

    @State var draft = ServerDraft()
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var connectTask: Task<Void, Never>?

    var onConnect: ((ServerDraft) async throws -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name".localized, text: $draft.name, prompt: Text("Optional".localized))
                    TextField("Address".localized, text: $draft.urlString, prompt: Text("https://music.example.com:4533"))
                        .textContentType(.URL)
                }

                Section {
                    TextField("Username".localized, text: $draft.username)
                        .textContentType(.username)
                    SecureField("Password".localized, text: $draft.password)
                        .textContentType(.password)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(isConnecting)

            Divider()

            HStack(spacing: 10) {
                if isConnecting {
                    ProgressView()
                        .controlSize(.small)
                }

                Spacer()

                Button("Cancel".localized, role: .cancel) {
                    cancelConnection()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Connect".localized) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.isValid || isConnecting)
            }
            .padding()
        }
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear {
            cancelConnection()
        }
    }

    private func cancelConnection() {
        connectTask?.cancel()
        connectTask = nil
        isConnecting = false
    }

    private func submit() {
        guard let url = draft.normalizedURL else { return }

        connectTask?.cancel()
        errorMessage = nil
        isConnecting = true

        let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? (url.host ?? "Server".localized) : trimmedName
        let cleanUsername = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)

        connectTask = Task {
            defer { connectTask = nil }
            do {
                if let onConnect {
                    try await onConnect(draft)
                } else {
                    try await app.connect(
                        url: url.absoluteString,
                        username: cleanUsername,
                        password: draft.password,
                        authMode: .token,
                        allowInsecureHTTP: url.scheme?.lowercased() == "http",
                        profileName: resolvedName
                    )
                }
                guard !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError {
                isConnecting = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isConnecting = false
            }
        }
    }
}
