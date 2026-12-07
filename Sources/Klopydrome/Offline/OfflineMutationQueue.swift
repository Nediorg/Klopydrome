import Foundation
import NavidromeClient

struct QueuedStarAction: Codable, Equatable, Sendable {
    let id: String
    let kind: StarKind
    let isStarred: Bool
    let timestamp: Date
}

struct QueuedRatingAction: Codable, Equatable, Sendable {
    let songID: String
    let rating: Int
    let timestamp: Date
}

enum QueuedPlaylistActionType: String, Codable, Sendable {
    case addSongs
    case create
    case removeSongs
}

struct QueuedPlaylistAction: Codable, Equatable, Sendable {
    let id: String
    let type: QueuedPlaylistActionType
    let playlistID: String?
    let playlistName: String?
    let songIDs: [String]
    let indices: [Int]?
    let comment: String?
    let isPublic: Bool?
    let timestamp: Date

    init(
        id: String,
        type: QueuedPlaylistActionType,
        playlistID: String? = nil,
        playlistName: String? = nil,
        songIDs: [String] = [],
        indices: [Int]? = nil,
        comment: String? = nil,
        isPublic: Bool? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.type = type
        self.playlistID = playlistID
        self.playlistName = playlistName
        self.songIDs = songIDs
        self.indices = indices
        self.comment = comment
        self.isPublic = isPublic
        self.timestamp = timestamp
    }
}

struct OfflineMutations: Codable, Equatable, Sendable {
    var stars: [String: QueuedStarAction] = [:]
    var ratings: [String: QueuedRatingAction] = [:]
    var playlists: [QueuedPlaylistAction] = []

    static func starKey(id: String, kind: StarKind) -> String {
        "\(kind.rawValue):\(id)"
    }

    var isEmpty: Bool {
        stars.isEmpty && ratings.isEmpty && playlists.isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case stars, ratings, playlists
    }

    init(
        stars: [String: QueuedStarAction] = [:],
        ratings: [String: QueuedRatingAction] = [:],
        playlists: [QueuedPlaylistAction] = []
    ) {
        self.stars = stars
        self.ratings = ratings
        self.playlists = playlists
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.stars = try container.decodeIfPresent([String: QueuedStarAction].self, forKey: .stars) ?? [:]
        self.ratings = try container.decodeIfPresent([String: QueuedRatingAction].self, forKey: .ratings) ?? [:]
        self.playlists = try container.decodeIfPresent([QueuedPlaylistAction].self, forKey: .playlists) ?? []
    }
}

actor OfflineMutationStore {
    nonisolated let fileURL: URL
    private var mutations: OfflineMutations

    init(fileURL: URL) {
        self.fileURL = fileURL
        self.mutations = Self.loadMutations(from: fileURL)
    }

    init(serverHost: String) {
        let storeURL = SwiftDataOfflineRepository.storeURL(forServer: serverHost)
        let serverDir = storeURL.deletingLastPathComponent()
        let url = serverDir.appendingPathComponent("offline_mutations.json")
        self.fileURL = url

        let legacyRoot = CacheManager.root(forServer: serverHost)
        let legacyURL = legacyRoot
            .appendingPathComponent("metadata", isDirectory: true)
            .appendingPathComponent("offline_mutations.json")
        var readURL = url
        if !FileManager.default.fileExists(atPath: url.path),
           FileManager.default.fileExists(atPath: legacyURL.path) {
            if (try? FileManager.default.moveItem(at: legacyURL, to: url)) == nil {
                readURL = legacyURL
            }
        }

        self.mutations = Self.loadMutations(from: readURL)
    }

    private static func loadMutations(from url: URL) -> OfflineMutations {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return OfflineMutations()
        }
        guard let data = try? Data(contentsOf: url) else {
            return OfflineMutations()
        }
        do {
            return try JSONDecoder().decode(OfflineMutations.self, from: data)
        } catch {
            OfflineMigration.quarantineFile(at: url)
            return OfflineMutations()
        }
    }

    func currentMutations() -> OfflineMutations {
        mutations
    }

    func recordStar(id: String, kind: StarKind, isStarred: Bool) {
        let key = OfflineMutations.starKey(id: id, kind: kind)
        mutations.stars.removeValue(forKey: id)
        mutations.stars[key] = QueuedStarAction(
            id: id,
            kind: kind,
            isStarred: isStarred,
            timestamp: Date()
        )
        persist()
    }

    func recordRating(songID: String, rating: Int) {
        mutations.ratings[songID] = QueuedRatingAction(
            songID: songID,
            rating: rating,
            timestamp: Date()
        )
        persist()
    }

    func removeStars(ids: Set<String>) {
        mutations.stars = mutations.stars.filter { key, action in
            !ids.contains(key) && !ids.contains(action.id)
        }
        persist()
    }

    func removeStars(matching flushed: [String: Date]) {
        guard !flushed.isEmpty else { return }
        for (key, timestamp) in flushed where mutations.stars[key]?.timestamp == timestamp {
            mutations.stars.removeValue(forKey: key)
        }
        persist()
    }

    func removeRatings(ids: Set<String>) {
        for id in ids {
            mutations.ratings.removeValue(forKey: id)
        }
        persist()
    }

    func removeRatings(matching flushed: [String: Date]) {
        guard !flushed.isEmpty else { return }
        for (songID, timestamp) in flushed where mutations.ratings[songID]?.timestamp == timestamp {
            mutations.ratings.removeValue(forKey: songID)
        }
        persist()
    }

    func rewritePlaylistID(from tempID: String, to realID: String) {
        var changed = false
        mutations.playlists = mutations.playlists.map { action in
            guard action.playlistID == tempID, action.type != .create else { return action }
            changed = true
            return QueuedPlaylistAction(
                id: action.id,
                type: action.type,
                playlistID: realID,
                playlistName: action.playlistName,
                songIDs: action.songIDs,
                indices: action.indices,
                comment: action.comment,
                isPublic: action.isPublic,
                timestamp: action.timestamp
            )
        }
        if changed {
            persist()
        }
    }

    func recordPlaylistAdd(playlistID: String, songIDs: [String]) {
        let action = QueuedPlaylistAction(
            id: UUID().uuidString,
            type: .addSongs,
            playlistID: playlistID,
            playlistName: nil,
            songIDs: songIDs,
            comment: nil,
            timestamp: Date()
        )
        mutations.playlists.append(action)
        persist()
    }

    func recordPlaylistCreate(tempID: String? = nil, name: String, songIDs: [String], comment: String?, isPublic: Bool? = nil) {
        let action = QueuedPlaylistAction(
            id: UUID().uuidString,
            type: .create,
            playlistID: tempID,
            playlistName: name,
            songIDs: songIDs,
            comment: comment,
            isPublic: isPublic,
            timestamp: Date()
        )
        mutations.playlists.append(action)
        persist()
    }

    func recordPlaylistRemove(playlistID: String, indices: [Int]) {
        let action = QueuedPlaylistAction(
            id: UUID().uuidString,
            type: .removeSongs,
            playlistID: playlistID,
            indices: indices,
            timestamp: Date()
        )
        mutations.playlists.append(action)
        persist()
    }

    func removePlaylists(ids: Set<String>) {
        mutations.playlists.removeAll { ids.contains($0.id) }
        persist()
    }

    func clear() {
        mutations = OfflineMutations()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func persist() {
        if mutations.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(mutations) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
