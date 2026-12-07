import SwiftUI
import NavidromeClient

struct PlaylistContextMenuItems: View {
    @Environment(AppState.self) private var app
    let playlist: PlaylistSummary

    var onRename: (() -> Void)? = nil
    var onEditRules: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    private var hasSongs: Bool { (playlist.songCount ?? 0) > 0 }
    private var followed: Bool { app.isFollowed(playlist) }
    private var canEdit: Bool { app.canEditPlaylist(playlist) }

    var body: some View {
        if canEdit {
            Button("Edit…".localized) {
                guard app.confirmOfflineAction() else { return }
                if let onRename {
                    onRename()
                } else {
                    app.openCreatePlaylist(existing: playlist)
                }
            }
            .disabled(app.isOfflineSession)
            if playlist.isSmart {
                Button("Edit Rules…".localized) {
                    guard app.confirmOfflineAction() else { return }
                    if let onEditRules {
                        onEditRules()
                    } else {
                        app.openSmartPlaylistEditor(server: ServerSmartPlaylist(summary: playlist))
                    }
                }
                .disabled(app.isOfflineSession)
            }
        }

        if hasSongs {
            Divider()
            Button(L10n.format("format.play", playlist.displayName)) {
                Task { await app.play(playlist) }
            }
            Button(L10n.format("format.shuffle", playlist.displayName)) {
                Task { await app.playShuffled(playlist) }
            }
            Button("Play Next".localized) {
                Task { await app.playNext(playlist) }
            }
            Button("Play Later".localized) {
                Task { await app.playLater(playlist) }
            }
        }

        Divider()
        Button((followed ? "Unstar" : "Star").localized) {
            app.toggleFollow(playlist)
        }
        if canEdit {
            Button((playlist.isPublic == true ? "Make Private" : "Make Public").localized) {
                guard app.confirmOfflineAction() else { return }
                Task { await app.togglePlaylistVisibility(playlist) }
            }
            .disabled(app.isOfflineSession)
        }

        Divider()
        if app.isPlaylistDownloading(playlist.id) {
            Button("Cancel Download".localized) {
                app.cancelPlaylistDownload(playlist.id)
            }
        } else {
            Button("Download Playlist".localized) {
                app.cachePlaylist(playlist)
            }
            .disabled(app.isOfflineSession)
        }
        Divider()
        Button("Duplicate".localized) {
            guard app.confirmOfflineAction() else { return }
            Task { await app.duplicatePlaylist(playlist) }
        }
        .disabled(app.isOfflineSession)
        Button("Share…".localized) {
            app.presentShare(ShareTarget(entityID: playlist.id, title: playlist.displayName, kind: .playlist))
        }
        .disabled(app.isOfflineSession)
        if canEdit {
            Divider()
            Button("Delete from Library".localized, role: .destructive) {
                guard app.confirmOfflineAction() else { return }
                if let onDelete {
                    onDelete()
                } else {
                    Task { await app.deletePlaylist(playlist) }
                }
            }
            .disabled(app.isOfflineSession)
        }
    }
}
