import SwiftUI
import NavidromeClient
import AppKit
import Foundation

struct SharesManagerView: View {
    @Environment(AppState.self) private var app
    @State private var shares: [SubsonicShare] = []
    @State private var loading = true
    @State private var loadError: String?
    @State private var revokeError: String?
    @State private var loadTask: Task<Void, Never>?
    @State private var sharePendingRevocation: SubsonicShare?
    @State private var copiedShareID: String?
    @State private var sortOrder = [KeyPathComparator(\SubsonicShare.sortCreated, order: .reverse)]

    private static let compactDate = Date.FormatStyle()
        .day(.twoDigits).month(.twoDigits).year()
        .hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits)

    var body: some View {
        Group {
            if let loadError {
                DetailUnavailableView(
                    title: "Failed to load links".localized,
                    systemImage: "wifi.exclamationmark",
                    message: loadError,
                    onRetry: { triggerLoad() }
                )
            } else if loading && shares.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shares.isEmpty {
                ContentUnavailableView(
                    "No Active Links".localized,
                    systemImage: "link",
                    description: Text("Public links you create will appear here.".localized)
                )
            } else {
                sharesTable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: app.sessionGeneration) {
            await runLoad()
        }
        .onChange(of: app.isConnected) { _, isConnected in
            if isConnected {
                triggerLoad()
            } else {
                loadTask?.cancel()
                shares = []
                loadError = nil
                loading = false
            }
        }
        .onDisappear {
            loadTask?.cancel()
        }
        .alert(
            "Failed to revoke link".localized,
            isPresented: Binding(
                get: { revokeError != nil },
                set: { if !$0 { revokeError = nil } }
            )
        ) {
            Button("Close".localized, role: .cancel) { revokeError = nil }
        } message: {
            Text(revokeError ?? "")
        }
        .confirmationDialog(
            "Revoke link?".localized,
            isPresented: Binding(
                get: { sharePendingRevocation != nil },
                set: { if !$0 { sharePendingRevocation = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Revoke".localized, role: .destructive) {
                if let share = sharePendingRevocation {
                    revoke(share)
                }
                sharePendingRevocation = nil
            }
            Button("Cancel".localized, role: .cancel) {
                sharePendingRevocation = nil
            }
        } message: {
            Text("The link will stop working for all users.".localized)
        }
    }

    private var sharesTable: some View {
        Table(shares.sorted(using: sortOrder), sortOrder: $sortOrder) {
            TableColumn("Title".localized, value: \.sortTitle) { share in
                Text(share.sortTitle).lineLimit(1)
            }
            TableColumn("Created".localized, value: \.sortCreated) { share in
                Text(share.sortCreated, format: Self.compactDate)
                    .foregroundStyle(.secondary)
            }
            .width(min: 110, ideal: 130)
            TableColumn("Expires".localized, value: \.sortExpires) { share in
                if share.sortExpires == .distantFuture {
                    Text("—").foregroundStyle(.secondary)
                } else {
                    Text(share.sortExpires, format: Self.compactDate)
                        .foregroundStyle(.secondary)
                }
            }
            .width(min: 110, ideal: 130)
            TableColumn("Views".localized, value: \.sortVisits) { share in
                Text("\(share.sortVisits)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(70)
            TableColumn("") { share in
                HStack(spacing: 8) {
                    Button {
                        copyLink(share)
                    } label: {
                        Image(systemName: copiedShareID == share.id ? "checkmark" : "doc.on.doc")
                    }
                    .help("Copy Link".localized)

                    Button(role: .destructive) {
                        sharePendingRevocation = share
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("Revoke Link".localized)
                }
                .buttonStyle(.borderless)
            }
            .width(52)
        }
    }

    private func copyLink(_ share: SubsonicShare) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(share.url, forType: .string)
        copiedShareID = share.id
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if copiedShareID == share.id {
                copiedShareID = nil
            }
        }
    }

    private func triggerLoad() {
        loadTask?.cancel()
        loadTask = Task { await load() }
    }

    private func runLoad() async {
        loadTask?.cancel()
        let task = Task { await load() }
        loadTask = task
        await task.value
    }

    private func load() async {
        guard !Task.isCancelled else { return }
        guard let client = app.client, !app.isOfflineSession else {
            shares = []
            loadError = nil
            loading = false
            return
        }
        let epoch = app.activeSessionEpoch
        shares = []
        loading = true
        loadError = nil
        defer {
            if !Task.isCancelled && app.activeSessionEpoch == epoch {
                loading = false
            }
        }
        do {
            let fetched = try await client.getShares()
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
            shares = fetched
            loadError = nil
        } catch {
            if error is CancellationError || Task.isCancelled || app.activeSessionEpoch != epoch { return }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
            loadError = error.localizedDescription
        }
    }

    private func revoke(_ share: SubsonicShare) {
        guard let client = app.client, !app.isOfflineSession else { return }
        let epoch = app.activeSessionEpoch
        Task {
            do {
                try await client.deleteShare(id: share.id)
                guard app.activeSessionEpoch == epoch else { return }
                shares.removeAll { $0.id == share.id }
            } catch {
                if error is CancellationError || Task.isCancelled || app.activeSessionEpoch != epoch { return }
                let nsError = error as NSError
                if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
                revokeError = error.localizedDescription
            }
        }
    }
}

extension SubsonicShare {
    var sortTitle: String {
        if let description, !description.isEmpty { return description }
        if let title = entry?.first?.title, !title.isEmpty { return title }
        return "Public Link".localized
    }

    var sortCreated: Date {
        created.flatMap(SubsonicDate.parse) ?? .distantPast
    }

    var sortExpires: Date {
        guard let expires, !expires.isEmpty else { return .distantFuture }
        return SubsonicDate.parse(expires) ?? .distantFuture
    }

    var sortVisits: Int { visitCount ?? 0 }
}
