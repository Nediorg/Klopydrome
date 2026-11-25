import AppKit
import NavidromeClient

@MainActor
func showGoToMenu(for song: SubsonicSong, app: AppState) {
    let menu = buildGoToMenu(for: song, app: app)
    if let event = NSApp.currentEvent,
       let view = event.window?.contentView ?? NSApp.keyWindow?.contentView {
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        return
    }
    guard let window = NSApp.keyWindow, let view = window.contentView else { return }
    let location = window.convertPoint(fromScreen: NSEvent.mouseLocation)
    guard let fakeEvent = NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: location,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: 0,
        clickCount: 1,
        pressure: 1
    ) else { return }
    NSMenu.popUpContextMenu(menu, with: fakeEvent, for: view)
}

@MainActor
private func buildGoToMenu(for song: SubsonicSong, app: AppState) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    SongActionMenuBuilder.addArtistNavigationItem(to: menu, for: song, app: app)
    if let albumId = song.albumId {
        menu.addItem(SongMenuActionItem(
            title: "Go to Album".localized,
            systemImage: "square.stack"
        ) {
            app.openAlbumInLibrary(.nowPlayingSummary(from: song, albumID: albumId))
        })
    }
    addGoToPlaylistItems(to: menu, for: song, app: app)
    return menu
}

@MainActor
private func addGoToPlaylistItems(to menu: NSMenu, for song: SubsonicSong, app: AppState) {
    if let current = app.player.currentPlaylist {
        menu.addItem(SongMenuActionItem(
            title: "Go to Playlist".localized,
            systemImage: "music.note.list"
        ) {
            app.openPlaylist(current)
        })
        return
    }
    if case .smartPlaylist(let smart) = app.player.playbackContext {
        menu.addItem(SongMenuActionItem(
            title: "Go to Playlist".localized,
            systemImage: "gearshape"
        ) {
            app.openSmartPlaylist(smart)
        })
        return
    }

    let containing = app.playlistsContaining(song)
    if containing.count == 1, let playlist = containing.first {
        menu.addItem(SongMenuActionItem(
            title: "Go to Playlist".localized,
            systemImage: "music.note.list"
        ) {
            app.openPlaylist(playlist)
        })
    } else if containing.count > 1 {
        let parent = NSMenuItem(title: "Go to Playlist".localized, action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "music.note.list", accessibilityDescription: nil)
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for playlist in containing {
            submenu.addItem(SongMenuActionItem(title: playlist.displayName) {
                app.openPlaylist(playlist)
            })
        }
        parent.submenu = submenu
        menu.addItem(parent)
    }
}
