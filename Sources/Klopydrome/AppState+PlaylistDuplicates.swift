import AppKit
import Foundation
import NavidromeClient

struct PlaylistDuplicateResolver {
    enum ResolutionResult: Equatable {
        case add(songs: [SubsonicSong])
        case needsUserPrompt(duplicates: [SubsonicSong], allTargets: [SubsonicSong])
        case nothingToAdd
    }

    static func resolve(
        targets: [SubsonicSong],
        existingSongs: [SubsonicSong],
        action: DuplicatePlaylistAction
    ) -> ResolutionResult {
        guard !targets.isEmpty else { return .nothingToAdd }
        let existingIDs = Set(existingSongs.map(\.id))
        let duplicates = targets.filter { existingIDs.contains($0.id) }

        guard !duplicates.isEmpty else {
            return .add(songs: targets)
        }

        switch action {
        case .allow:
            return .add(songs: targets)
        case .skip:
            let unique = targets.filter { !existingIDs.contains($0.id) }
            return unique.isEmpty ? .nothingToAdd : .add(songs: unique)
        case .ask:
            return .needsUserPrompt(duplicates: duplicates, allTargets: targets)
        }
    }
}

extension AppState {
    static let duplicatePlaylistActionKey = "duplicatePlaylistAction"

    var duplicatePlaylistAction: DuplicatePlaylistAction {
        get {
            access(keyPath: \.duplicatePlaylistAction)
            guard let raw = UserDefaults.standard.string(forKey: Self.duplicatePlaylistActionKey),
                  let action = DuplicatePlaylistAction(rawValue: raw) else {
                return .ask
            }
            return action
        }
        set {
            withMutation(keyPath: \.duplicatePlaylistAction) {
                UserDefaults.standard.set(newValue.rawValue, forKey: Self.duplicatePlaylistActionKey)
            }
        }
    }

    enum DuplicateUserChoice {
        case addAll
        case addUnique
        case cancel
    }

    @MainActor
    func addSongsCheckingDuplicates(_ targets: [SubsonicSong], to playlist: PlaylistSummary) async {
        guard !targets.isEmpty else { return }
        guard confirmOfflineAction() else { return }

        let existing = await playlistSongs(for: playlist)
        let resolution = PlaylistDuplicateResolver.resolve(
            targets: targets,
            existingSongs: existing,
            action: duplicatePlaylistAction
        )

        switch resolution {
        case .add(let songs):
            await addToPlaylist(songs, playlistID: playlist.id)
        case .nothingToAdd:
            break
        case .needsUserPrompt(let duplicates, let allTargets):
            let choice = promptPlaylistDuplicates(duplicates: duplicates, allTargets: allTargets, playlist: playlist)
            switch choice {
            case .addAll:
                await addToPlaylist(allTargets, playlistID: playlist.id)
            case .addUnique:
                let existingIDs = Set(existing.map(\.id))
                let unique = allTargets.filter { !existingIDs.contains($0.id) }
                if !unique.isEmpty {
                    await addToPlaylist(unique, playlistID: playlist.id)
                }
            case .cancel:
                break
            }
        }
    }

    @MainActor
    private func promptPlaylistDuplicates(
        duplicates: [SubsonicSong],
        allTargets: [SubsonicSong],
        playlist: PlaylistSummary
    ) -> DuplicateUserChoice {
        if allTargets.count == 1 {
            return promptSingleDuplicate(songTitle: allTargets[0].displayTitle, playlist: playlist)
        } else if duplicates.count == allTargets.count {
            return promptAllDuplicates(count: allTargets.count, playlist: playlist)
        } else {
            return promptPartialDuplicates(
                duplicatesCount: duplicates.count,
                totalCount: allTargets.count,
                playlist: playlist
            )
        }
    }

    @MainActor
    private func promptSingleDuplicate(
        songTitle: String,
        playlist: PlaylistSummary
    ) -> DuplicateUserChoice {
        promptAddCopies(
            message: L10n.format("format.playlist.duplicate.singleTitle", songTitle, playlist.displayName),
            informativeText: "Add a copy of this track?".localized,
            confirmTitle: "Add Copy".localized
        )
    }

    @MainActor
    private func promptAllDuplicates(
        count: Int,
        playlist: PlaylistSummary
    ) -> DuplicateUserChoice {
        promptAddCopies(
            message: L10n.format("format.playlist.duplicate.allTitle", count, playlist.displayName),
            informativeText: "Add copies of these tracks?".localized,
            confirmTitle: "Add Copies".localized
        )
    }

    @MainActor
    private func promptAddCopies(
        message: String,
        informativeText: String,
        confirmTitle: String
    ) -> DuplicateUserChoice {
        let alert = NSAlert.makeSuppressible(
            message: message,
            informativeText: informativeText,
            buttons: [confirmTitle, "Cancel".localized]
        )
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            if alert.suppressionButton?.state == .on { duplicatePlaylistAction = .allow }
            return .addAll
        }
        if alert.suppressionButton?.state == .on { duplicatePlaylistAction = .skip }
        return .cancel
    }

    @MainActor
    private func promptPartialDuplicates(
        duplicatesCount: Int,
        totalCount: Int,
        playlist: PlaylistSummary
    ) -> DuplicateUserChoice {
        let alert = NSAlert.makeSuppressible(
            message: L10n.format(
                "format.playlist.duplicate.multipleTitle",
                duplicatesCount,
                totalCount,
                playlist.displayName
            ),
            informativeText: "You can skip existing songs or add copies.".localized,
            buttons: ["Skip Duplicates".localized, "Add All".localized, "Cancel".localized]
        )
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            if alert.suppressionButton?.state == .on { duplicatePlaylistAction = .skip }
            return .addUnique
        } else if response == .alertSecondButtonReturn {
            if alert.suppressionButton?.state == .on { duplicatePlaylistAction = .allow }
            return .addAll
        } else {
            return .cancel
        }
    }
}

extension NSAlert {
    @MainActor
    static func makeSuppressible(
        message: String,
        informativeText: String,
        buttons: [String],
        style: NSAlert.Style = .informational
    ) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = message
        alert.informativeText = informativeText
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Do not ask again".localized
        for (index, title) in buttons.enumerated() {
            let button = alert.addButton(withTitle: title)
            if index == buttons.count - 1 {
                button.keyEquivalent = "\u{1b}"
            }
        }
        return alert
    }
}
