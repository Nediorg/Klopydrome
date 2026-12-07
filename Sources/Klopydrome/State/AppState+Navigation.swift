import Dispatch
import Foundation
import NavidromeClient

extension SubsonicAlbum {
    static func nowPlayingSummary(from song: SubsonicSong, albumID: String) -> Self {
        Self(
            id: albumID,
            title: song.album,
            album: song.album,
            name: song.album,
            artist: song.albumArtist ?? song.artist,
            artistId: song.albumArtistId ?? song.artistId,
            coverArt: song.coverArt,
            year: song.year,
            genre: song.genre
        )
    }
}

extension Artist {
    static func nowPlayingSummary(from song: SubsonicSong, artistID: String) -> Self {
        Self(id: artistID, name: song.artist ?? song.albumArtist ?? "Unknown Artist")
    }
}

extension AppState {
    func presentInMainWindow(_ present: @escaping @MainActor () -> Void) {
        guard MiniPlayerPanelController.shared.isVisible else {
            present()
            return
        }
        MiniPlayerPanelController.shared.closeForLibraryNavigation()
        DispatchQueue.main.async {
            present()
        }
    }

    func inspectSong(_ song: SubsonicSong) {
        inspectingSong = song
        if MiniPlayerPanelController.shared.isPanelActive {
            MiniPlayerPanelController.shared.closeForLibraryNavigation()
        }
    }

    func presentShare(_ target: ShareTarget) {
        guard confirmOfflineAction() else { return }
        presentInMainWindow { self.shareTarget = target }
    }

    func createShareLink(
        for target: ShareTarget,
        expires: Date?,
        downloadable: Bool,
        description: String? = nil
    ) async throws -> String {
        guard let api = navidrome else { throw ShareError.notConfigured }
        do {
            let share = try await api.createShare(
                resourceIds: [target.entityID],
                description: description,
                expiresAt: expires,
                downloadable: downloadable
            )
            return api.baseURL.appendingPathComponent("share").appendingPathComponent(share.id).absoluteString
        } catch let NavidromeAPIError.http(code, _) where code == 404 {
            throw ShareError.sharingDisabled
        }
    }

    func openAlbumInLibrary(_ album: SubsonicAlbum) {
        pushDestination(.album(album))
    }

    func openSongDetails(_ song: SubsonicSong) {
        pushDestination(.song(song))
    }

    func openArtistInLibrary(_ artist: Artist) {
        pushDestination(.artist(artist))
    }

    func openPlaylist(_ playlist: PlaylistSummary) {
        recordRecentPlaylist(playlist.id)
        pushDestination(.playlist(playlist))
    }

    func selectSection(_ section: NavigationState.Section) {
        nav.selected = section
        nav.selectedPlaylist = nil
        nav.history.removeAll()
        nav.forwardHistory.removeAll()
        nav.navVersion += 1
    }

    func selectPlaylist(_ playlist: PlaylistSummary) {
        nav.selected = .playlists
        nav.selectedPlaylist = playlist
        nav.history.removeAll()
        nav.forwardHistory.removeAll()
        nav.navVersion += 1
    }

    func pushDestination(_ destination: NavigationState.Destination) {
        MiniPlayerPanelController.shared.closeForLibraryNavigation()
        nav.history.append(destination)
        nav.forwardHistory.removeAll()
        nav.navVersion += 1
    }

    func openSmartPlaylist(_ playlist: SmartPlaylist) {
        if let summary = library.playlists.first(where: { $0.id == playlist.id }) {
            openPlaylist(summary)
            return
        }
        let fallback = PlaylistSummary(id: playlist.id, name: playlist.name, validUntil: "smart")
        openPlaylist(fallback)
    }

    var canNavigateBack: Bool {
        !nav.history.isEmpty || nav.selectedPlaylist != nil
    }

    var canNavigateForward: Bool {
        !nav.forwardHistory.isEmpty
    }

    func navigateBack() {
        if let last = nav.history.popLast() {
            nav.forwardHistory.append(last)
        } else if let playlist = nav.selectedPlaylist {
            nav.forwardHistory.append(.playlist(playlist))
            nav.selected = .playlists
            nav.selectedPlaylist = nil
        }
        nav.navVersion += 1
    }

    func navigateForward() {
        guard let next = nav.forwardHistory.popLast() else { return }
        nav.history.append(next)
        nav.navVersion += 1
    }

    func playlistsContaining(_ song: SubsonicSong) -> [PlaylistSummary] {
        var result: [PlaylistSummary] = []
        for playlist in library.playlists {
            if let detail = library.playlistDetails[playlist.id],
               detail.entry?.contains(where: { $0.id == song.id }) == true {
                result.append(playlist)
                continue
            }
            if let state = playlistLoadStates[playlist.id],
               state.songs.contains(where: { $0.id == song.id }) {
                result.append(playlist)
            }
        }
        return result
    }

    func toggleLibrarySection(_ section: NavigationState.Section) {
        nav.toggleLibrarySection(section)
        if !nav.visibleLibrarySections.contains(nav.selected) &&
            NavigationState.customizableLibrarySections.contains(nav.selected) {
            if let first = NavigationState.customizableLibrarySections.first(where: {
                nav.visibleLibrarySections.contains($0)
            }) {
                nav.selected = first
            } else {
                nav.selected = .home
            }
        }
    }

    func openGenre(_ genreName: String) {
        pushDestination(.genre(genreName))
    }
}
