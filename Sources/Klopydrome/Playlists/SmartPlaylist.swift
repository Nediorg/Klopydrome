import Foundation
import NavidromeClient

struct SmartPlaylist: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var genre: String?
    var starredOnly = false
    var minPlayCount: Int?
    var minRating: Int?
    var limit: Int?
    var shuffleOrder = false
    var query: SmartQuery?

    var trimmedGenre: String? {
        guard let genre = genre?.trimmingCharacters(in: .whitespaces), !genre.isEmpty else { return nil }
        return genre
    }

    var resolvedQuery: SmartQuery? {
        if let query { return query }
        var rules: [QueryExpr] = []
        if let g = trimmedGenre {
            rules.append(QueryExpr(rule: .is, field: "genre", value: .string(g)))
        }
        if starredOnly {
            rules.append(QueryExpr(rule: .is, field: "starred", value: .bool(true)))
        }
        if let minPlayCount {
            rules.append(QueryExpr(rule: .gte, field: "playCount", value: .number(Double(minPlayCount))))
        }
        if let minRating {
            rules.append(QueryExpr(rule: .gte, field: "rating", value: .number(Double(minRating))))
        }
        guard !rules.isEmpty else { return nil }
        return SmartQuery(root: QueryExpr(group: .all, children: rules), sort: shuffleOrder ? "random" : nil, limit: limit)
    }
}
