import Foundation
import NavidromeClient

enum ServerSmartPlaylistError: LocalizedError {
    case missingRules
    case invalidRules(String)

    var errorDescription: String? {
        switch self {
        case .missingRules:
            return "Unavailable".localized
        case .invalidRules(let message):
            return message
        }
    }
}

extension SmartQuery {
    init(decodingNDJSON ndjson: NDJSON) throws {
        let data = try JSONEncoder().encode(ndjson)
        self = try JSONDecoder().decode(SmartQuery.self, from: data)
    }

    init?(ndjson: NDJSON) {
        try? self.init(decodingNDJSON: ndjson)
    }

    func toNDJSON() throws -> NDJSON {
        let data = try JSONEncoder().encode(self)
        return try JSONDecoder().decode(NDJSON.self, from: data)
    }

    var ndjsonValue: NDJSON {
        (try? toNDJSON()) ?? .object([:])
    }
}

// MARK: - Server-side smart playlist (editor target)

struct ServerSmartPlaylist: Identifiable, Hashable {
    let id: String
    var name: String
    var isPublic: Bool?
    var comment: String?
    var query: SmartQuery?
}

extension ServerSmartPlaylist {
    init(summary: PlaylistSummary) {
        id = summary.id
        name = summary.displayName
        isPublic = summary.isPublic
        comment = summary.comment
        query = nil
    }
}

extension AppState {
    func fetchServerRules(id: String) async throws -> SmartQuery {
        guard let navidrome else { throw SmartPlaylistError.notConnected }
        let record = try await navidrome.getPlaylist(id: id)
        guard let rules = record.rules else { throw ServerSmartPlaylistError.missingRules }
        do {
            return try SmartQuery(decodingNDJSON: rules)
        } catch {
            throw ServerSmartPlaylistError.invalidRules(error.localizedDescription)
        }
    }

    func loadServerRules(id: String) async -> SmartQuery? {
        try? await fetchServerRules(id: id)
    }

    func saveServerRules(id: String, name: String, isPublic: Bool?,
                         comment: String?, query: SmartQuery) async throws {
        guard let navidrome else { throw SmartPlaylistError.notConnected }
        let rules = try query.toNDJSON()
        _ = try await navidrome.updatePlaylist(id: id, name: name, comment: comment,
                                               isPublic: isPublic, rules: rules)
        invalidatePlaylistDetail(for: id)
        await refreshPlaylists()
        if let updated = library.playlists.first(where: { $0.id == id }) {
            await reloadPlaylist(updated)
        }
    }

    @discardableResult
    func createServerPlaylist(name: String, comment: String?,
                              query: SmartQuery) async throws -> PlaylistSummary? {
        guard let navidrome else { throw SmartPlaylistError.notConnected }
        let rules = try query.toNDJSON()
        let created = try await navidrome.createPlaylist(name: name, comment: comment,
                                                         rules: rules)
        await refreshPlaylists()
        let id = created.id
        return library.playlists.first(where: { $0.id == id })
            ?? PlaylistSummary(id: id, name: name, comment: comment)
    }

    func showServerPlaylist(_ summary: PlaylistSummary) {
        selectPlaylist(summary)
    }

    func showPlaylistsGrid() {
        selectSection(.playlists)
    }
}
