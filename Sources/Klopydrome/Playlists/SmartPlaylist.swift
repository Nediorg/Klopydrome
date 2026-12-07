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
            rules.append(QueryExpr(rule: .is, field: "loved", value: .bool(true)))
        }
        if let minPlayCount {
            rules.append(QueryExpr(rule: .gt, field: "playcount", value: .number(Double(minPlayCount - 1))))
        }
        if let minRating {
            rules.append(QueryExpr(rule: .gt, field: "rating", value: .number(Double(minRating - 1))))
        }
        guard !rules.isEmpty else { return nil }
        return SmartQuery(root: QueryExpr(group: .all, children: rules), sort: shuffleOrder ? "random" : nil, limit: limit)
    }
}
