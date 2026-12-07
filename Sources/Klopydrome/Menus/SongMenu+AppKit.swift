import AppKit
import Foundation
import NavidromeClient

struct SongMenuExtraAction {
    let title: String
    let systemImage: String?
    let action: () -> Void

    init(title: String, systemImage: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }
}

@MainActor
final class SongMenuActionItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void

    init(
        title: String,
        systemImage: String? = nil,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.handler = action
        super.init(title: title, action: #selector(performAction), keyEquivalent: "")
        self.target = self
        self.isEnabled = isEnabled
        if let systemImage {
            self.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        }
    }

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        return isEnabled
    }

    @objc private func performAction() {
        handler()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
enum SongActionMenuBuilder {
    static func addPlaybackItems(to menu: NSMenu, ctx: SongActionContext, onPlay: (() -> Void)?) {
        if let onPlay {
            menu.addItem(SongMenuActionItem(
                title: "Play".localized,
                systemImage: "play.fill",
                isEnabled: ctx.isPlayableOffline,
                action: onPlay
            ))
        }
        menu.addItem(SongMenuActionItem(
            title: "Play Next".localized,
            systemImage: "text.line.first.and.arrowtriangle.forward",
            isEnabled: ctx.isPlayableOffline
        ) {
            ctx.app.playNext(ctx.targets)
        })
        menu.addItem(SongMenuActionItem(
            title: "Play Later".localized,
            systemImage: "text.line.last.and.arrowtriangle.forward",
            isEnabled: ctx.isPlayableOffline
        ) {
            ctx.app.playLater(ctx.targets)
        })
    }

    static func addPlaylistSubmenu(to menu: NSMenu, ctx: SongActionContext) {
        let playlistMenu = NSMenu(title: "Add to Playlist".localized)
        playlistMenu.autoenablesItems = false
        playlistMenu.addItem(SongMenuActionItem(
            title: "New Playlist".localized,
            systemImage: "plus.circle"
        ) {
            guard ctx.app.confirmOfflineAction() else { return }
            ctx.app.presentInMainWindow {
                ctx.app.openCreatePlaylist(songs: ctx.targets)
            }
        })

        let playlists = ctx.editablePlaylists
        let recents = ctx.recentEditablePlaylists
        if !recents.isEmpty {
            playlistMenu.addItem(.separator())
            let header = NSMenuItem(title: "Recent".localized, action: nil, keyEquivalent: "")
            header.isEnabled = false
            playlistMenu.addItem(header)
            for playlist in recents {
                playlistMenu.addItem(SongMenuActionItem(title: playlist.displayName) {
                    guard ctx.app.confirmOfflineAction() else { return }
                    Task { await ctx.app.addSongsCheckingDuplicates(ctx.targets, to: playlist, skipOfflineConfirm: true) }
                })
            }
        }

        if !playlists.isEmpty {
            playlistMenu.addItem(.separator())
            if !recents.isEmpty {
                let header = NSMenuItem(title: "All Playlists".localized, action: nil, keyEquivalent: "")
                header.isEnabled = false
                playlistMenu.addItem(header)
            }
            for playlist in playlists {
                playlistMenu.addItem(SongMenuActionItem(title: playlist.displayName) {
                    guard ctx.app.confirmOfflineAction() else { return }
                    Task { await ctx.app.addSongsCheckingDuplicates(ctx.targets, to: playlist, skipOfflineConfirm: true) }
                })
            }
        }

        let parentItem = NSMenuItem(title: "Add to Playlist".localized, action: nil, keyEquivalent: "")
        parentItem.image = NSImage(systemSymbolName: "text.badge.plus", accessibilityDescription: nil)
        parentItem.submenu = playlistMenu
        menu.addItem(parentItem)
    }

    static func addFavoriteAndDownloadItems(to menu: NSMenu, ctx: SongActionContext) {
        menu.addItem(SongMenuActionItem(
            title: (ctx.isStarred ? "Unstar" : "Star").localized,
            systemImage: ctx.isStarred ? "star.slash" : "star"
        ) {
            ctx.toggleStar()
        })

        if ctx.primaryDownloading {
            menu.addItem(SongMenuActionItem(
                title: "Cancel Download".localized,
                systemImage: "xmark.circle"
            ) {
                ctx.cancelDownload()
            })
        } else {
            menu.addItem(SongMenuActionItem(
                title: (ctx.primaryCached ? "Delete Download" : "Download").localized,
                systemImage: ctx.primaryCached ? "trash" : "arrow.down.circle",
                isEnabled: !ctx.app.isOfflineSession || ctx.primaryCached
            ) {
                ctx.toggleDownload()
            })
        }
        menu.addItem(SongMenuActionItem(
            title: "Save File As…".localized,
            systemImage: "square.and.arrow.down",
            isEnabled: !ctx.app.isOfflineSession || ctx.app.isCached(ctx.song)
        ) {
            ctx.app.downloadTrack(ctx.song)
        })
    }

    static func addRatingSubmenu(to menu: NSMenu, ctx: SongActionContext) {
        let rateMenu = NSMenu(title: "Rate".localized)
        rateMenu.autoenablesItems = false
        let sharedRating = ctx.sharedRating
        for star in 1...5 {
            let item = SongMenuActionItem(title: "\(star) \(Pluralized.star(star))") {
                ctx.rate(star)
            }
            if star == sharedRating {
                item.state = .on
            }
            rateMenu.addItem(item)
        }
        let parentItem = NSMenuItem(title: "Rate".localized, action: nil, keyEquivalent: "")
        parentItem.image = NSImage(systemSymbolName: "star", accessibilityDescription: nil)
        parentItem.submenu = rateMenu
        menu.addItem(parentItem)
    }

    static func addArtistNavigationItem(to menu: NSMenu, for song: SubsonicSong, app: AppState) {
        let collaborators = SongCollaborators.parse(from: song, library: app.library)
        if collaborators.count > 1 {
            let parentItem = NSMenuItem(title: "Go to Artist".localized, action: nil, keyEquivalent: "")
            parentItem.image = NSImage(systemSymbolName: "music.mic", accessibilityDescription: nil)
            let subMenu = NSMenu()
            subMenu.autoenablesItems = false
            for artist in collaborators {
                subMenu.addItem(SongMenuActionItem(title: artist.name) {
                    app.openArtistInLibrary(artist)
                })
            }
            parentItem.submenu = subMenu
            menu.addItem(parentItem)
        } else if let singleArtist = collaborators.first {
            menu.addItem(SongMenuActionItem(
                title: "Go to Artist".localized,
                systemImage: "music.mic"
            ) {
                app.openArtistInLibrary(singleArtist)
            })
        }
    }

    static func addNavigationItems(to menu: NSMenu, ctx: SongActionContext) {
        menu.addItem(SongMenuActionItem(
            title: "Create Station".localized,
            systemImage: "dot.radiowaves.left.and.right",
            isEnabled: !ctx.app.isOfflineSession
        ) {
            ctx.app.playStation(from: ctx.song)
        })

        if let albumId = ctx.song.albumId {
            menu.addItem(SongMenuActionItem(
                title: "Show album in Library".localized,
                systemImage: "square.stack"
            ) {
                ctx.app.openAlbumInLibrary(.nowPlayingSummary(from: ctx.song, albumID: albumId))
            })
        }

        addArtistNavigationItem(to: menu, for: ctx.song, app: ctx.app)
        addPlaylistNavigationItem(to: menu, ctx: ctx)
    }

    private static func addPlaylistNavigationItem(to menu: NSMenu, ctx: SongActionContext) {
        guard ctx.playlist == nil else { return }
        if let targetPlaylist = ctx.effectivePlaylist {
            menu.addItem(SongMenuActionItem(
                title: "Go to Playlist".localized,
                systemImage: "music.note.list"
            ) {
                ctx.app.openPlaylist(targetPlaylist)
            })
        } else if ctx.song.id == ctx.app.player.currentSong?.id,
                  case .smartPlaylist(let smart) = ctx.app.player.playbackContext {
            menu.addItem(SongMenuActionItem(
                title: "Go to Playlist".localized,
                systemImage: "gearshape"
            ) {
                ctx.app.openSmartPlaylist(smart)
            })
        }
    }

    static func addMetadataItems(to menu: NSMenu, ctx: SongActionContext) {
        menu.addItem(SongMenuActionItem(
            title: "Get Info…".localized,
            systemImage: "info.circle"
        ) {
            ctx.app.inspectSong(ctx.song)
        })

        menu.addItem(SongMenuActionItem(
            title: "Copy".localized,
            systemImage: "doc.on.doc"
        ) {
            ctx.copySummary()
        })

        menu.addItem(SongMenuActionItem(
            title: "Share…".localized,
            systemImage: "square.and.arrow.up",
            isEnabled: !ctx.app.isOfflineSession
        ) {
            ctx.app.presentShare(ShareTarget(entityID: ctx.song.id, title: ctx.song.displayTitle, kind: .song))
        })
    }

    static func addExtraActions(to menu: NSMenu, extraActions: [SongMenuExtraAction]) {
        guard !extraActions.isEmpty else { return }
        for extra in extraActions {
            menu.addItem(SongMenuActionItem(
                title: extra.title,
                systemImage: extra.systemImage,
                action: extra.action
            ))
        }
        menu.addItem(.separator())
    }

    static func addPlaylistRemovalItem(to menu: NSMenu, ctx: SongActionContext) {
        guard let targetPlaylist = ctx.removablePlaylist else { return }
        menu.addItem(SongMenuActionItem(
            title: "Remove from Playlist".localized,
            systemImage: "trash"
        ) {
            ctx.removeFromPlaylist(targetPlaylist)
        })
    }
}

@MainActor
func buildSongActionMenu(
    for song: SubsonicSong,
    app: AppState,
    selection: [SubsonicSong] = [],
    playlist: PlaylistSummary? = nil,
    playlistIndex: Int? = nil,
    playlistIndices: [Int] = [],
    onPlay: (() -> Void)? = nil,
    extraActions: [SongMenuExtraAction] = []
) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let resolvedIndices = playlistIndices.isEmpty ? (playlistIndex.map { [$0] } ?? []) : playlistIndices
    let ctx = SongActionContext(
        app: app,
        song: song,
        selection: selection,
        playlist: playlist,
        playlistIndices: resolvedIndices
    )

    SongActionMenuBuilder.addExtraActions(to: menu, extraActions: extraActions)
    SongActionMenuBuilder.addPlaybackItems(to: menu, ctx: ctx, onPlay: onPlay)
    menu.addItem(.separator())
    SongActionMenuBuilder.addPlaylistSubmenu(to: menu, ctx: ctx)
    SongActionMenuBuilder.addPlaylistRemovalItem(to: menu, ctx: ctx)
    SongActionMenuBuilder.addFavoriteAndDownloadItems(to: menu, ctx: ctx)
    SongActionMenuBuilder.addRatingSubmenu(to: menu, ctx: ctx)
    menu.addItem(.separator())
    SongActionMenuBuilder.addNavigationItems(to: menu, ctx: ctx)
    menu.addItem(.separator())
    SongActionMenuBuilder.addMetadataItems(to: menu, ctx: ctx)
    return menu
}
