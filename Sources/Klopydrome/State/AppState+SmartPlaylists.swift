import Foundation
import NavidromeClient

private enum ServerSmartPlaylistError: LocalizedError {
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

    func saveServerRules(
        id: String,
        name: String,
        isPublic: Bool?,
        comment: String?,
        query: SmartQuery
    ) async throws {
        guard let navidrome else { throw SmartPlaylistError.notConnected }
        let rules = try query.toNDJSON()
        _ = try await navidrome.updatePlaylist(
            id: id,
            name: name,
            comment: comment,
            isPublic: isPublic,
            rules: rules
        )
        invalidatePlaylistDetail(for: id)
        await refreshPlaylists()
        if let updated = library.playlists.first(where: { $0.id == id }) {
            await reloadPlaylist(updated)
        }
    }

    @discardableResult
    func createServerPlaylist(
        name: String,
        comment: String?,
        query: SmartQuery
    ) async throws -> PlaylistSummary? {
        guard let navidrome else { throw SmartPlaylistError.notConnected }
        let rules = try query.toNDJSON()
        let created = try await navidrome.createPlaylist(
            name: name,
            comment: comment,
            rules: rules
        )
        await refreshPlaylists()
        let id = created.id
        return library.playlists.first(where: { $0.id == id })
            ?? PlaylistSummary(id: id, name: name, comment: comment)
    }

    func previewSmartQuery(_ query: SmartQuery) async throws -> [SubsonicSong] {
        guard let navidrome, let client, allowsNetworkRequests else {
            throw SmartPlaylistError.notConnected
        }
        try Task.checkCancellation()
        let tempName = "__preview_\(UUID().uuidString.prefix(8))"
        let rules = query.ndjsonValue
        let created = try await Task.detached {
            try await navidrome.createPlaylist(
                name: tempName,
                comment: nil,
                isPublic: false,
                rules: rules
            )
        }.value
        let fetchResult: Result<[SubsonicSong], Error>
        do {
            try Task.checkCancellation()
            fetchResult = .success(try await client.getPlaylist(id: created.id)?.entry ?? [])
        } catch {
            fetchResult = .failure(error)
        }
        await deletePlaylistIgnoringCancellation(id: created.id, using: client)
        return try fetchResult.get()
    }

    private func deletePlaylistIgnoringCancellation(id: String, using client: SubsonicClient) async {
        await Task.detached {
            try? await client.deletePlaylist(id: id)
        }.value
    }
}
