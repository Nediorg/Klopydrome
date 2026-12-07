import XCTest
@testable import Klopydrome
import NavidromeClient

@MainActor
final class AppStateNavigationTests: XCTestCase {

    // MARK: - Album Sorting

    private func album(
        _ id: String,
        title: String,
        year: Int? = nil,
        playCount: Int? = nil,
        created: String? = nil
    ) -> SubsonicAlbum {
        SubsonicAlbum(id: id, title: title, playCount: playCount, created: created, year: year)
    }

    func testMissingYearsUseNameAsStableTieBreaker() {
        let albums = [album("z", title: "Zulu"), album("a", title: "Alpha")]

        XCTAssertEqual(sortedAlbums(albums, by: .release, descending: false).map(\.id), ["a", "z"])
    }

    func testMissingPlayCountsUseNameAsStableTieBreaker() {
        let albums = [album("z", title: "Zulu"), album("a", title: "Alpha")]

        XCTAssertEqual(sortedAlbums(albums, by: .playCount, descending: true).map(\.id), ["a", "z"])
    }

    func testMissingCreatedDatesUseNameAsStableTieBreaker() {
        let albums = [album("z", title: "Zulu"), album("a", title: "Alpha")]

        XCTAssertEqual(sortedAlbums(albums, by: .recentlyAdded, descending: false).map(\.id), ["a", "z"])
    }

    // MARK: - Ratings & Star Overrides

    func testToggleStarWithoutClientKeepsOverride() {
        let app = AppState()
        let song = SubsonicSong(id: "s1")
        app.toggleStar(song)
        XCTAssertTrue(app.isStarred(song))
        app.toggleStar(song)
        XCTAssertFalse(app.isStarred(song))
    }

    func testSetRatingWithoutClientKeepsOverride() {
        let app = AppState()
        let song = SubsonicSong(id: "s1", userRating: 2)
        app.setRating(5, for: song)
        XCTAssertEqual(app.effectiveRating(for: song), 5)
    }

    // MARK: - Now Playing & Library Navigation

    func testNowPlayingSummaryPreservesAlbumHeaderMetadata() {
        let song = SubsonicSong(
            id: "song-1",
            title: "Track",
            album: "Album",
            artist: "Track Artist",
            year: 2026,
            genre: "Electronic",
            coverArt: "cover-1",
            albumId: "album-1",
            artistId: "artist-1",
            albumArtist: "Album Artist"
        )

        let album = SubsonicAlbum.nowPlayingSummary(from: song, albumID: "album-1")

        XCTAssertEqual(album.id, "album-1")
        XCTAssertEqual(album.title, "Album")
        XCTAssertEqual(album.album, "Album")
        XCTAssertEqual(album.name, "Album")
        XCTAssertEqual(album.artist, "Album Artist")
        XCTAssertEqual(album.artistId, "artist-1")
        XCTAssertEqual(album.coverArt, "cover-1")
        XCTAssertEqual(album.year, 2026)
        XCTAssertEqual(album.genre, "Electronic")
    }

    func testNowPlayingSummaryUsesTrackArtistWhenAlbumArtistIsMissing() {
        let song = SubsonicSong(id: "song-1", album: "Album", artist: "Track Artist")

        let album = SubsonicAlbum.nowPlayingSummary(from: song, albumID: "album-1")

        XCTAssertEqual(album.artist, "Track Artist")
    }

    func testOpenAlbumInLibraryPublishesMainNavigationIntent() {
        let app = AppState()
        let album = SubsonicAlbum(id: "album-1", title: "Album")

        app.openAlbumInLibrary(album)

        XCTAssertEqual(app.nav.history.last, .album(album))
        XCTAssertNil(app.nav.selectedPlaylist)
    }

    func testOpenSongDetailsPublishesPendingSongWithoutTouchingSidebarSelection() {
        let app = AppState()
        app.nav.selectedPlaylist = PlaylistSummary(id: "pl-1", name: "PL", songCount: 3)
        let song = SubsonicSong(id: "song-1", title: "Track")

        app.openSongDetails(song)

        XCTAssertEqual(app.nav.history.last, .song(song))
        XCTAssertNotNil(app.nav.selectedPlaylist)
    }

    func testOpenArtistInLibraryFromPlaylistPreservesSelectedPlaylist() {
        let app = AppState()
        let playlist = PlaylistSummary(id: "pl-1", name: "PL", songCount: 3)
        app.nav.selectedPlaylist = playlist
        let artist = Artist(id: "art-1", name: "Artist One")

        app.openArtistInLibrary(artist)

        XCTAssertEqual(app.nav.history.last, .artist(artist))
        XCTAssertEqual(app.nav.selectedPlaylist?.id, "pl-1")

        app.navigateBack()
        XCTAssertTrue(app.nav.history.isEmpty)
        XCTAssertEqual(app.nav.selectedPlaylist?.id, "pl-1")
    }

    func testOpenAlbumInLibraryFromPlaylistPreservesSelectedPlaylist() {
        let app = AppState()
        let playlist = PlaylistSummary(id: "pl-1", name: "PL", songCount: 3)
        app.nav.selectedPlaylist = playlist
        let album = SubsonicAlbum(id: "alb-1", title: "Album One")

        app.openAlbumInLibrary(album)

        XCTAssertEqual(app.nav.history.last, .album(album))
        XCTAssertEqual(app.nav.selectedPlaylist?.id, "pl-1")

        app.navigateBack()
        XCTAssertTrue(app.nav.history.isEmpty)
        XCTAssertEqual(app.nav.selectedPlaylist?.id, "pl-1")
    }

    func testNavigationHistoryForwardAndBackward() {
        let app = AppState()
        let album1 = SubsonicAlbum(id: "alb-1", title: "Album 1")
        let album2 = SubsonicAlbum(id: "alb-2", title: "Album 2")

        XCTAssertFalse(app.canNavigateBack)
        XCTAssertFalse(app.canNavigateForward)

        app.openAlbumInLibrary(album1)
        XCTAssertTrue(app.canNavigateBack)
        XCTAssertFalse(app.canNavigateForward)
        XCTAssertEqual(app.nav.history.count, 1)

        app.openAlbumInLibrary(album2)
        XCTAssertEqual(app.nav.history.count, 2)
        XCTAssertFalse(app.canNavigateForward)

        app.navigateBack()
        XCTAssertEqual(app.nav.history.count, 1)
        XCTAssertTrue(app.canNavigateForward)
        XCTAssertEqual(app.nav.forwardHistory.count, 1)

        app.navigateForward()
        XCTAssertEqual(app.nav.history.count, 2)
        XCTAssertFalse(app.canNavigateForward)

        app.navigateBack()
        XCTAssertTrue(app.canNavigateForward)
        let album3 = SubsonicAlbum(id: "alb-3", title: "Album 3")
        app.openAlbumInLibrary(album3)
        XCTAssertFalse(app.canNavigateForward)
        XCTAssertTrue(app.nav.forwardHistory.isEmpty)
    }

    func testSpaceBarResponderFilterIgnoresTablesAndYieldsToInputs() {
        XCTAssertFalse(SpaceBarResponderFilter.shouldYield(to: NSTableView()))
        XCTAssertFalse(SpaceBarResponderFilter.shouldYield(to: NSOutlineView()))
        XCTAssertTrue(SpaceBarResponderFilter.shouldYield(to: NSTextView()))
        XCTAssertTrue(SpaceBarResponderFilter.shouldYield(to: NSTextField()))
        XCTAssertTrue(SpaceBarResponderFilter.shouldYield(to: NSSearchField()))
        XCTAssertTrue(SpaceBarResponderFilter.shouldYield(to: NSButton()))
        XCTAssertTrue(SpaceBarResponderFilter.shouldYield(to: QuickLookCover.NSQuickLookView()))
    }

    func testCommandPaletteWiresOpenSettingsAndDisablesServerActionsOffline() {
        let app = AppState()
        app.isOfflineSession = true
        var openedSettings = false

        let items = CommandPaletteView.makeLocalItems(for: app) {
            openedSettings = true
        }

        let settingsItem = items.first(where: { $0.id == "nav_settings" })
        XCTAssertNotNil(settingsItem)
        settingsItem?.action()
        XCTAssertTrue(openedSettings)

        XCTAssertEqual(items.first(where: { $0.id == "act_new_smart_playlist" })?.isDisabled, true)
        XCTAssertEqual(items.first(where: { $0.id == "act_scan_library" })?.isDisabled, true)
        XCTAssertEqual(items.first(where: { $0.id == "act_new_playlist" })?.isDisabled, false)
    }

    func testCreatePlaylistOfflineReturnsCreatedLocalDetail() async throws {
        let app = AppState()
        app.serverConfig.suppressOfflineActionWarning = true
        app.isOfflineSession = true

        let detail = try await app.createPlaylist(
            name: "Offline Mix",
            songs: [SubsonicSong(id: "s1", title: "Track", duration: 90)]
        )

        XCTAssertNotNil(detail)
        XCTAssertEqual(detail?.name, "Offline Mix")
        XCTAssertEqual(app.library.playlists.first?.name, "Offline Mix")
    }
}
