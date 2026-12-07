import SwiftUI
import NavidromeClient

struct GenresView: View {
    @Environment(AppState.self) private var app

    @State private var loading = true
    @State private var loadError: String?
    @State private var cachedIndexes: [GenreIndex] = []
    @State private var hasBuiltIndexes = false

    struct GenreIndex: Identifiable {
        var id: String { name }
        let name: String
        let genres: [Genre]
    }

    private var genres: [Genre] {
        if app.isOfflineSession {
            return app.offlineGenres(from: app.downloadedSongs)
        }
        return app.availableGenres
    }

    private func buildIndexes(from source: [Genre]) -> [GenreIndex] {
        let validGenres = source.filter { !($0.value ?? "").isEmpty }
        let grouped = Dictionary(grouping: validGenres) { genre -> String in
            guard let first = (genre.value ?? "").first else { return "#" }
            let letter = String(first).uppercased()
            return letter.rangeOfCharacter(from: .letters) != nil ? letter : "#"
        }
        return grouped.map { letter, items in
            GenreIndex(
                name: letter,
                genres: items.sorted {
                    ($0.value ?? "").localizedCaseInsensitiveCompare($1.value ?? "") == .orderedAscending
                }
            )
        }
        .sorted {
            if $0.name == "#" { return false }
            if $1.name == "#" { return true }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func rebuildIndexes() {
        cachedIndexes = buildIndexes(from: genres)
        hasBuiltIndexes = true
    }

    var body: some View {
        let currentIndexes = hasBuiltIndexes ? cachedIndexes : buildIndexes(from: genres)
        Group {
            if let loadError {
                DetailUnavailableView(
                    title: "Failed to load".localized,
                    systemImage: "wifi.exclamationmark",
                    message: loadError,
                    onRetry: { Task { await load() } }
                )
            } else if loading && currentIndexes.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if currentIndexes.isEmpty {
                DetailUnavailableView(
                    title: "No Genres".localized,
                    systemImage: "guitars",
                    message: "There are no tagged genres in your library yet.".localized
                )
            } else {
                List {
                    ForEach(currentIndexes) { index in
                        Section(index.name) {
                            ForEach(index.genres) { genre in
                                let name = genre.value ?? "Unknown Genre".localized
                                Button {
                                    app.openGenre(name)
                                } label: {
                                    HStack(spacing: 12) {
                                        CircularGenreArt(name: name)
                                        Text(name)
                                            .font(AMFont.rowTitle)
                                            .foregroundStyle(AMColor.primaryText)
                                        Spacer()
                                        if let count = genre.songCount, count > 0 {
                                            Text("\(count) \(Pluralized.song(count))")
                                                .font(AMFont.rowSubtitle)
                                                .foregroundStyle(AMColor.secondaryText)
                                        } else if let count = genre.albumCount, count > 0 {
                                            Text("\(count) \(Pluralized.album(count))")
                                                .font(AMFont.rowSubtitle)
                                                .foregroundStyle(AMColor.secondaryText)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(app.isConnected)|\(app.isOfflineSession)|\(app.nav.navVersion)") {
            rebuildIndexes()
            await loadIfNeeded()
        }
        .onChange(of: app.availableGenres) { rebuildIndexes() }
        .onChange(of: app.downloadedSongs) {
            if app.isOfflineSession { rebuildIndexes() }
        }
        .onChange(of: app.isOfflineSession) { rebuildIndexes() }
        .refreshable {
            if app.isOfflineSession {
                _ = await app.reconnect()
            } else {
                await load()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .foregroundRefreshRequested)) { _ in
            if loadError != nil {
                Task { await load() }
            }
        }
    }

    private func loadIfNeeded() async {
        if app.isOfflineSession {
            loadError = nil
            loading = false
            return
        }
        guard app.client != nil else { return }
        guard app.availableGenres.isEmpty else {
            loading = false
            return
        }
        await load()
    }

    private func load() async {
        if app.isOfflineSession {
            loadError = nil
            loading = false
            return
        }
        guard let client = app.client else {
            loading = false
            return
        }
        let epoch = app.activeSessionEpoch
        if app.availableGenres.isEmpty { loading = true }
        defer { loading = false }
        do {
            let genres = try await client.getGenres()
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
            app.availableGenres = genres
            loadError = nil
            await app.persistGenresToDisk()
        } catch {
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
            if app.availableGenres.isEmpty {
                loadError = error.localizedDescription
            }
        }
    }
}

private struct CircularGenreArt: View {
    let name: String
    var size: CGFloat = 40

    var body: some View {
        let initial = name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "?"
        ZStack {
            Circle().fill(Color.primary.opacity(0.08))
            Text(initial)
                .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
