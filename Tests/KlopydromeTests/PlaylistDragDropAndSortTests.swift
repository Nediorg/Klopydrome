import XCTest
@testable import Klopydrome
import NavidromeClient

final class PlaylistDragDropAndSortTests: XCTestCase {
    func testTrackDragPayloadCodableRoundTrip() throws {
        let payload1 = TrackDragPayload.song("s-1")
        let data1 = try JSONEncoder().encode(payload1)
        let decoded1 = try JSONDecoder().decode(TrackDragPayload.self, from: data1)
        XCTAssertEqual(payload1, decoded1)

        let payload2 = TrackDragPayload.songs(["s-1", "s-2", "s-3"])
        let data2 = try JSONEncoder().encode(payload2)
        let decoded2 = try JSONDecoder().decode(TrackDragPayload.self, from: data2)
        XCTAssertEqual(payload2, decoded2)

        let payload3 = TrackDragPayload.queueItem(index: 4, songID: "s-4")
        let data3 = try JSONEncoder().encode(payload3)
        let decoded3 = try JSONDecoder().decode(TrackDragPayload.self, from: data3)
        XCTAssertEqual(payload3, decoded3)

        let payload4 = TrackDragPayload.playlistTrack(playlistID: "pl-1", index: 2, songID: "s-2")
        let data4 = try JSONEncoder().encode(payload4)
        let decoded4 = try JSONDecoder().decode(TrackDragPayload.self, from: data4)
        XCTAssertEqual(payload4, decoded4)
    }

    @MainActor
    func testResolveSongsByIDs() {
        let app = AppState()
        let song1 = SubsonicSong(id: "s-1", title: "Song 1", album: "Album 1", artist: "Artist A")
        let song2 = SubsonicSong(id: "s-2", title: "Song 2", album: "Album 2", artist: "Artist B")
        let song3 = SubsonicSong(id: "s-3", title: "Song 3", album: "Album 1", artist: "Artist A")

        app.player.setQueue([song1, song2])
        app.downloadedSongs = [song3]

        let resolved = app.resolveSongs(byIDs: ["s-3", "s-1", "non-existent"])
        XCTAssertEqual(resolved.count, 2)
        XCTAssertEqual(resolved[0].id, "s-3")
        XCTAssertEqual(resolved[1].id, "s-1")
    }

    @MainActor
    func testResolveSongsIncludesFavoritesAndHistory() {
        let app = AppState()
        let favSong = SubsonicSong(id: "fav-1", title: "Track Fav", artist: "Artist A")
        let histSong = SubsonicSong(id: "hist-1", title: "Track Hist", artist: "Artist B")

        app.library.favoritesSongs = [favSong]
        app.player.history = [histSong]

        let resolved = app.resolveSongs(byIDs: ["hist-1", "fav-1"])
        XCTAssertEqual(resolved.map(\.id), ["hist-1", "fav-1"])
    }

    @MainActor
    func testPlaylistReorderedDestinationMath() {
        XCTAssertEqual(PlaylistDetailView.reorderedDestination(from: 0, to: 3, count: 4), 2)
        XCTAssertEqual(PlaylistDetailView.reorderedDestination(from: 0, to: 4, count: 4), 3)
        XCTAssertEqual(PlaylistDetailView.reorderedDestination(from: 3, to: 1, count: 4), 1)
        XCTAssertEqual(PlaylistDetailView.reorderedDestination(from: 3, to: 0, count: 4), 0)
        XCTAssertNil(PlaylistDetailView.reorderedDestination(from: 1, to: 1, count: 4))
        XCTAssertNil(PlaylistDetailView.reorderedDestination(from: 1, to: 2, count: 4))
    }

    @MainActor
    func testQueueMoveDestinationSupportsEndOfQueueWithoutOutOfBounds() {
        XCTAssertEqual(QueuePanelView.queueMoveDestination(from: 0, to: 3, count: 3), 3)
        XCTAssertEqual(QueuePanelView.queueMoveDestination(from: 0, to: 2, count: 3), 2)
        XCTAssertEqual(QueuePanelView.queueMoveDestination(from: 2, to: 0, count: 3), 0)
        XCTAssertNil(QueuePanelView.queueMoveDestination(from: 0, to: 0, count: 3))
        XCTAssertNil(QueuePanelView.queueMoveDestination(from: 0, to: 1, count: 3))

        let player = Player()
        let songs = (0..<3).map { SubsonicSong(id: "q-\($0)", title: "Track \($0)", artist: "Artist") }
        player.setQueue(songs, startAt: 0, autoPlay: false, recordHistory: false)

        if let dest = QueuePanelView.queueMoveDestination(from: 0, to: player.queue.count, count: player.queue.count) {
            player.move(fromOffsets: IndexSet(integer: 0), toOffset: dest)
        }
        XCTAssertEqual(player.queue.map(\.id), ["q-1", "q-2", "q-0"])
    }

    @MainActor
    func testSongRowEquatableDetectsListVersionChange() {
        let song = SubsonicSong(id: "s-1", title: "Track", album: "Alb", artist: "Art")
        let rowV1 = SongRow(song: song, index: 0, listVersion: 1)
        let rowV1Same = SongRow(song: song, index: 0, listVersion: 1)
        let rowV2 = SongRow(song: song, index: 0, listVersion: 2)

        XCTAssertEqual(rowV1, rowV1Same)
        XCTAssertNotEqual(rowV1, rowV2)
    }

    @MainActor
    func testArtistCoverArtLookupMatchesByIDAndName() {
        let app = AppState()
        app.downloadedSongs = [
            SubsonicSong(id: "s1", title: "T", artist: "Alpha", coverArt: "cov-song", artistId: "ar-1")
        ]
        app.library.albums = [
            SubsonicAlbum(id: "al1", title: "Alb", artist: "Beta", artistId: "ar-2", coverArt: "cov-album")
        ]
        let lookup = app.artistCoverArtLookup()
        XCTAssertEqual(lookup.byID["ar-1"], "cov-song")
        XCTAssertEqual(lookup.byName["alpha"], "cov-song")
        XCTAssertEqual(lookup.byID["ar-2"], "cov-album")
        XCTAssertEqual(lookup.byName["beta"], "cov-album")
    }

    @MainActor
    func testSongRowSelectionWithDuplicateTracksIsolatesIndividualRows() {
        let songA = SubsonicSong(id: "s-a", title: "Track A", artist: "Artist")
        let songB = SubsonicSong(id: "s-b", title: "Track B", artist: "Artist")
        let songC = SubsonicSong(id: "s-c", title: "Track C", artist: "Artist")
        let songD = SubsonicSong(id: "s-d", title: "Track D", artist: "Artist")
        let songE = SubsonicSong(id: "s-e", title: "Track E", artist: "Artist")
        let raw = [songA, songA, songB, songC, songD, songB, songE]
        let items = raw.enumerated().map { idx, song in
            PlaylistIndexedSong(displayIndex: idx, playlistIndex: idx, song: song, id: "\(idx)_\(song.id)")
        }
        let orderedIDs = items.map(\.id)

        var selection = SongRowSelection()
        selection.toggle("3_s-c", orderedRowIDs: orderedIDs, modifiers: [])
        let v1 = selection.version
        selection.toggle("2_s-b", orderedRowIDs: orderedIDs, modifiers: .shift)
        XCTAssertGreaterThan(selection.version, v1)
        XCTAssertEqual(selection.ids, ["2_s-b", "3_s-c"])
        XCTAssertFalse(selection.isSelected("5_s-b"))
        XCTAssertEqual(selection.selectedItems(from: items).map(\.playlistIndex), [2, 3])

        selection.toggle("5_s-b", orderedRowIDs: orderedIDs, modifiers: [])
        selection.toggle("6_s-e", orderedRowIDs: orderedIDs, modifiers: .shift)
        XCTAssertEqual(selection.ids, ["5_s-b", "6_s-e"])
        XCTAssertFalse(selection.isSelected("2_s-b"))
        XCTAssertEqual(selection.selectedItems(from: items).map(\.playlistIndex), [5, 6])
    }

    @MainActor
    func testSongRowEquatableDetectsSelectionVersionChange() {
        let song = SubsonicSong(id: "s-1", title: "Track", album: "Alb", artist: "Art")
        let firstSelectedV1 = SongRow(song: song, index: 0, isSelected: true, selectionVersion: 1)
        let firstSelectedV2 = SongRow(song: song, index: 0, isSelected: true, selectionVersion: 2)
        let unselectedA = SongRow(song: song, index: 0, isSelected: false, selectionVersion: 0)
        let unselectedB = SongRow(song: song, index: 0, isSelected: false, selectionVersion: 0)

        XCTAssertNotEqual(firstSelectedV1, firstSelectedV2)
        XCTAssertEqual(unselectedA, unselectedB)
    }

    @MainActor
    func testSongActionContextAppliesStarAndRatingUniformlyToMultipleTracksAndDuplicates() {
        let app = AppState()
        app.serverConfig = .empty
        app.isOfflineSession = false
        let songA = SubsonicSong(id: "s-a", title: "Track A", artist: "Art", starred: "2026-01-01", userRating: 5)
        let songB = SubsonicSong(id: "s-b", title: "Track B", artist: "Art")

        let ctx = SongActionContext(app: app, song: songA, selection: [songA, songB, songA])
        XCTAssertFalse(ctx.isStarred)
        XCTAssertNil(ctx.sharedRating)

        ctx.toggleStar()
        XCTAssertTrue(app.isStarred(songA))
        XCTAssertTrue(app.isStarred(songB))
        XCTAssertTrue(ctx.isStarred)

        ctx.toggleStar()
        XCTAssertFalse(app.isStarred(songA))
        XCTAssertFalse(app.isStarred(songB))

        ctx.rate(5)
        XCTAssertEqual(app.effectiveRating(for: songA), 5)
        XCTAssertEqual(app.effectiveRating(for: songB), 5)
        XCTAssertEqual(ctx.sharedRating, 5)

        ctx.rate(5)
        XCTAssertEqual(app.effectiveRating(for: songA), 0)
        XCTAssertEqual(app.effectiveRating(for: songB), 0)
        XCTAssertNil(ctx.sharedRating)
    }

    @MainActor
    func testSongActionContextRemovesAllSelectedPlaylistIndices() async {
        let app = AppState()
        app.serverConfig = .empty
        app.isOfflineSession = false
        let songA = SubsonicSong(id: "s-a", title: "A", artist: "Art")
        let songB = SubsonicSong(id: "s-b", title: "B", artist: "Art")
        let songC = SubsonicSong(id: "s-c", title: "C", artist: "Art")
        let summary = PlaylistSummary(
            id: "pl-dup",
            name: "Mix",
            comment: nil,
            owner: nil,
            coverArt: nil,
            songCount: 5,
            duration: 500,
            isPublic: false
        )
        var state = PlaylistLoadState(summary: summary)
        state.detail = PlaylistDetail(summary: summary)
        state.songs = [songA, songA, songB, songC, songB]
        state.phase = .complete
        app.playlistLoadStates[summary.id] = state

        let ctx = SongActionContext(
            app: app,
            song: songB,
            selection: [songB, songC],
            playlist: summary,
            playlistIndices: [2, 3]
        )
        ctx.removeFromPlaylist(summary)
        for _ in 0..<40 where (app.playlistLoadStates[summary.id]?.songs.count ?? 0) != 3 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(app.playlistLoadStates[summary.id]?.songs.map(\.id), ["s-a", "s-a", "s-b"])
    }

    @MainActor
    func testContainerDropModifierResolvesTargetRowIndicesFromTopDown() {
        let h: CGFloat = 46
        let count = 5
        let boundsHeight = h * CGFloat(count) + 32

        XCTAssertEqual(
            PlaylistContainerDropModifier.resolvedRowIndex(
                localPoint: NSPoint(x: 100, y: boundsHeight - 10),
                boundsHeight: boundsHeight, rowHeight: h, rowCount: count
            ),
            0
        )
        XCTAssertEqual(
            PlaylistContainerDropModifier.resolvedRowIndex(
                localPoint: NSPoint(x: 100, y: boundsHeight - 30),
                boundsHeight: boundsHeight, rowHeight: h, rowCount: count
            ),
            1
        )
        XCTAssertEqual(
            PlaylistContainerDropModifier.resolvedRowIndex(
                localPoint: NSPoint(x: 100, y: 10),
                boundsHeight: boundsHeight, rowHeight: h, rowCount: count
            ),
            5
        )
    }

    @MainActor
    func testSongRowEquatableTracksBuiltInDragFlag() {
        let song = SubsonicSong(id: "s-1", title: "Track", album: "Alb", artist: "Art")
        let rowA = SongRow(song: song, index: 0, enableBuiltInDrag: true)
        let rowB = SongRow(song: song, index: 0, enableBuiltInDrag: false)
        XCTAssertNotEqual(rowA, rowB)
    }
}
