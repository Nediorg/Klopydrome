import Foundation
import NavidromeClient

enum SmartPlaylistError: LocalizedError {
    case notConnected

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "No connection to server.".localized
        }
    }
}

extension SmartQuery {
    init(decodingNDJSON ndjson: NDJSON) throws {
        let data = try JSONEncoder().encode(ndjson)
        self = try JSONDecoder().decode(SmartQuery.self, from: data)
    }

    func toNDJSON() throws -> NDJSON {
        let data = try JSONEncoder().encode(self)
        return try JSONDecoder().decode(NDJSON.self, from: data)
    }

    var ndjsonValue: NDJSON {
        (try? toNDJSON()) ?? .object([:])
    }
}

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
