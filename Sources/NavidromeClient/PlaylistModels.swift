import Foundation

public struct PlaylistSummary: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String?
    public let comment: String?
    public let owner: String?
    public let coverArt: String?
    public let songCount: Int?
    public let duration: Int?
    public let created: String?
    public let changed: String?
    public let isPublic: Bool?
    public let isReadonly: Bool?
    public let validUntil: String?

    public var displayName: String { name?.isEmpty == false ? name! : id }

    public var isSmart: Bool { isReadonly != false && validUntil != nil && validUntil?.isEmpty == false }

    public init(id: String, name: String? = nil, comment: String? = nil, owner: String? = nil,
                coverArt: String? = nil, songCount: Int? = nil, duration: Int? = nil, created: String? = nil,
                changed: String? = nil, isPublic: Bool? = nil, isReadonly: Bool? = nil, validUntil: String? = nil) {
        self.id = id
        self.name = name
        self.comment = comment
        self.owner = owner
        self.coverArt = coverArt
        self.songCount = songCount
        self.duration = duration
        self.created = created
        self.changed = changed
        self.isPublic = isPublic
        self.isReadonly = isReadonly
        self.validUntil = validUntil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, comment, owner, coverArt, songCount, duration, created, changed
        case isPublic = "public"
        case isReadonly = "readonly"
        case validUntil
    }
}

public struct PlaylistDetail: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String?
    public let comment: String?
    public let owner: String?
    public let coverArt: String?
    public let songCount: Int?
    public let duration: Int?
    public let created: String?
    public let changed: String?
    public let isPublic: Bool?
    public let isReadonly: Bool?
    public let validUntil: String?
    public let entry: [SubsonicSong]?

    public var displayName: String { name?.isEmpty == false ? name! : id }

    public var isSmart: Bool { isReadonly != false && validUntil != nil && validUntil?.isEmpty == false }

    public init(id: String, name: String? = nil, comment: String? = nil, owner: String? = nil,
                coverArt: String? = nil, songCount: Int? = nil, duration: Int? = nil, created: String? = nil,
                changed: String? = nil, isPublic: Bool? = nil, isReadonly: Bool? = nil,
                validUntil: String? = nil, entry: [SubsonicSong]? = nil) {
        self.id = id
        self.name = name
        self.comment = comment
        self.owner = owner
        self.coverArt = coverArt
        self.songCount = songCount
        self.duration = duration
        self.created = created
        self.changed = changed
        self.isPublic = isPublic
        self.isReadonly = isReadonly
        self.validUntil = validUntil
        self.entry = entry
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, comment, owner, coverArt, songCount, duration, created, changed, entry
        case isPublic = "public"
        case isReadonly = "readonly"
        case validUntil
    }
}

public enum PlaylistChunk {
    case header(PlaylistDetail)
    case songs([SubsonicSong])
}

public extension PlaylistDetail {
    var summary: PlaylistSummary {
        PlaylistSummary(
            id: id, name: name, comment: comment, owner: owner,
            coverArt: coverArt, songCount: songCount, duration: duration,
            created: created, changed: changed, isPublic: isPublic,
            isReadonly: isReadonly, validUntil: validUntil
        )
    }

    init(summary: PlaylistSummary, entry: [SubsonicSong]? = nil) {
        self.init(
            id: summary.id, name: summary.name, comment: summary.comment,
            owner: summary.owner, coverArt: summary.coverArt,
            songCount: entry?.count ?? summary.songCount,
            duration: summary.duration, created: summary.created,
            changed: summary.changed, isPublic: summary.isPublic,
            isReadonly: summary.isReadonly, validUntil: summary.validUntil,
            entry: entry
        )
    }

    func withEntries(
        _ entries: [SubsonicSong],
        songCount: Int? = nil,
        duration: Int? = nil,
        changed: String? = nil
    ) -> PlaylistDetail {
        PlaylistDetail(
            id: id, name: name, comment: comment, owner: owner, coverArt: coverArt,
            songCount: songCount ?? entries.count,
            duration: duration ?? self.duration,
            created: created, changed: changed ?? self.changed,
            isPublic: isPublic, isReadonly: isReadonly, validUntil: validUntil,
            entry: entries
        )
    }
}

public extension PlaylistSummary {
    func updating(songCount: Int? = nil, duration: Int? = nil) -> PlaylistSummary {
        PlaylistSummary(
            id: id, name: name, comment: comment, owner: owner, coverArt: coverArt,
            songCount: songCount ?? self.songCount,
            duration: duration ?? self.duration,
            created: created, changed: changed, isPublic: isPublic,
            isReadonly: isReadonly, validUntil: validUntil
        )
    }
}
