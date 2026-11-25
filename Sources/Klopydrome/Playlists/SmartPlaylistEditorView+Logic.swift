import SwiftUI
import NavidromeClient
import UniformTypeIdentifiers

extension SmartPlaylistEditorView {

    func load() async {
        if var server {
            initialLoadState = .loading
            do {
                server.query = try await app.fetchServerRules(id: server.id)
                loadServer(server)
                initialLoadState = .ready
            } catch {
                initialLoadState = .failed(error.localizedDescription)
            }
            return
        }
        loadLocal()
        initialLoadState = .ready
    }

    func loadServer(_ server: ServerSmartPlaylist) {
        name = server.name
        orderText = server.query?.order
        if let query = server.query {
            model = QueryEditorModel(root: QueryNode(query: query))
            limitText = query.limit.map(String.init) ?? ""
            apply(query.sort)
        } else {
            model = QueryEditorModel(root: QueryNode(.group(.all)))
            limitText = ""
            sort = .random
            descending = false
            customSort = nil
            sortTouched = false
        }
        ruleCount = model.ruleCount()
        captureCleanState()
    }

    func loadLocal() {
        model = QueryEditorModel(root: QueryNode(.group(.all)))
        name = ""
        limitText = ""
        sort = .random
        descending = false
        customSort = nil
        orderText = nil
        sortTouched = false
        ruleCount = model.ruleCount()
        captureCleanState()
    }

    func captureCleanState() {
        originalName = name
        originalQuery = visualQuery()
        hasChanges = false
    }

    func apply(_ sortString: String?) {
        sortTouched = false
        customSort = nil
        if let sortString, let parsed = SmartSort(json: sortString) {
            sort = parsed
            descending = parsed != .random && sortString.hasPrefix("-")
        } else if let sortString {
            customSort = sortString
            sort = .title
            descending = false
        } else {
            sort = .random
            descending = false
        }
    }

    func markSortTouched() {
        hasChanges = true
        needsJSONSerialization = true
        sortTouched = true
        customSort = nil
    }

    var sortBinding: Binding<SmartSort> {
        Binding(get: { sort }, set: { sort = $0; markSortTouched() })
    }

    var descendingBinding: Binding<Bool> {
        Binding(get: { descending }, set: { descending = $0; markSortTouched() })
    }

    var limitBinding: Binding<String> {
        Binding(get: { limitText }, set: { newValue in
            limitText = newValue
            hasChanges = true
            needsJSONSerialization = true
        })
    }

    func visualQuery() -> SmartQuery {
        if let customSort, !sortTouched {
            return SmartQuery(root: model.root.mapExpr(), sort: customSort,
                              limit: Int(limitText), order: orderText)
        }
        return SmartQuery(root: model.root.mapExpr(),
                          sort: sort.json(descending: descending), limit: Int(limitText))
    }

    func serializeToJSON() {
        guard needsJSONSerialization else {
            jsonError = nil
            return
        }
        let query = visualQuery()
        guard let data = try? JSONEncoder().encode(query),
              let serialized = String(data: data, encoding: .utf8) else {
            return
        }
        if jsonText != serialized { jsonText = serialized }
        needsJSONSerialization = false
        jsonError = nil
    }

    func readFromJSONIfValid() {
        guard let data = jsonText.data(using: .utf8),
              let parser = try? JSONDecoder().decode(SmartQuery.self, from: data) else {
            jsonError = "Invalid JSON. Rules not changed.".localized
            return
        }
        guard parser != visualQuery() else {
            jsonError = nil
            return
        }

        jsonError = nil
        model = QueryEditorModel(root: QueryNode(query: parser))
        limitText = parser.limit.map(String.init) ?? ""
        orderText = parser.order
        apply(parser.sort)
        needsJSONSerialization = false
        hasChanges = true
    }

    func preview() {
        guard mode == .visual, !isLoading else { return }
        previewState = .loading
        showingPreview = true
        let query = visualQuery()
        Task {
            do {
                previewState = .loaded(try await app.previewSmartQuery(query))
            } catch {
                previewState = .failed(error.localizedDescription)
            }
        }
    }

    func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        guard let query = buildQueryOrReturnToJSON() else {
            jsonError = "Invalid JSON. Save canceled.".localized
            return
        }
        guard app.confirmOfflineAction() else { return }
        Task { @MainActor in
            do {
                if let server {
                    try await app.saveServerRules(id: server.id, name: trimmed,
                                                  isPublic: server.isPublic,
                                                  comment: server.comment, query: query)
                } else if let created = try await app.createServerPlaylist(name: trimmed, comment: nil, query: query) {
                    app.showServerPlaylist(created)
                }
                hasChanges = false
                dismissModal()
            } catch {
                jsonError = error.localizedDescription
            }
        }
    }

    func saveAs() {
        let trimmed = saveAsName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        saveAsPresented = false
        guard let query = buildQueryOrReturnToJSON() else {
            jsonError = "Invalid JSON. Save canceled.".localized
            return
        }
        guard app.confirmOfflineAction() else { return }
        name = trimmed
        let comment = server?.comment
        Task { @MainActor in
            do {
                if let summary = try await app.createServerPlaylist(name: trimmed, comment: comment, query: query) {
                    app.showServerPlaylist(summary)
                }
                hasChanges = false
                dismissModal()
            } catch {
                jsonError = error.localizedDescription
            }
        }
    }

    func buildQueryOrReturnToJSON() -> SmartQuery? {
        if mode == .json {
            guard let data = jsonText.data(using: .utf8),
                  let parser = try? JSONDecoder().decode(SmartQuery.self, from: data) else {
                return nil
            }
            return parser
        }
        return visualQuery()
    }
}

struct QueryDrag: Codable, Transferable, Hashable {
    let nodeID: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .data)
    }
}

enum SmartSort: String, CaseIterable {
    case title, artist, album, year, duration, playCount, rating, random

    var label: String {
        switch self {
        case .title: return "By Title"
        case .artist: return "By Artist"
        case .album: return "By Album"
        case .year: return "By Year"
        case .duration: return "By Duration"
        case .playCount: return "By Play Count"
        case .rating: return "By Rating"
        case .random: return "Random"
        }
    }

    var json: String {
        switch self {
        case .title: return "title"
        case .artist: return "artist"
        case .album: return "album"
        case .year: return "year"
        case .duration: return "duration"
        case .playCount: return "playcount"
        case .rating: return "rating"
        case .random: return "random"
        }
    }

    func json(descending: Bool) -> String {
        if self == .random { return json }
        return (descending ? "-" : "") + json
    }

    init?(json: String?) {
        guard let json else { return nil }
        let key = Self.strippedKey(json).lowercased()
        guard let parsed = Self.allCases.first(where: { $0.json == key }) else { return nil }
        self = parsed
    }

    private static func strippedKey(_ json: String) -> String {
        json.first == "-" || json.first == "+" ? String(json.dropFirst()) : json
    }
}

extension SmartPlaylistEditorView {
    var previewContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("View".localized)
                    .font(.headline)
                if case .loaded(let songs) = previewState, !songs.isEmpty {
                    Text(L10n.format("format.smartPlaylist.songs", songs.count))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            Divider()
            switch previewState {
            case .idle, .loading:
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Failed to load".localized, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry".localized) { preview() }
                }
            case .loaded(let songs) where songs.isEmpty:
                ContentUnavailableView {
                    Label("No Matches".localized, systemImage: "music.note.list")
                } description: {
                    Text("No songs match the current rules.".localized)
                }
            case .loaded(let songs):
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<songs.count, id: \.self) { index in
                            let song = songs[index]
                            QueueTrackRow(
                                song: song,
                                isCurrent: app.player.currentSong?.id == song.id,
                                showDivider: index < songs.count - 1
                            ) {
                                app.play(songs, at: index)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 520, height: 420)
    }

    func dismissModal() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}
