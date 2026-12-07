import XCTest
@testable import Klopydrome
import NavidromeClient

@MainActor
final class PlayerQueueTests: XCTestCase {

    // MARK: - Successor Preloading

    private func makeSong(_ id: String) -> SubsonicSong {
        SubsonicSong(id: id, title: id, duration: 180)
    }

    private func makePreloadPlayer(
        currentIndex: Int = 0,
        repeatMode: Player.RepeatMode = .off
    ) -> Player {
        let player = Player()
        player.queue = [makeSong("one"), makeSong("two"), makeSong("three")]
        player.currentIndex = currentIndex
        player.repeatMode = repeatMode
        return player
    }

    func testPreloadSelectsImmediateQueueSuccessor() {
        XCTAssertEqual(makePreloadPlayer().nextSongForPreloading?.id, "two")
    }

    func testPreloadWrapsAtQueueEndOnlyWhenRepeatAll() {
        XCTAssertNil(makePreloadPlayer(currentIndex: 2).nextSongForPreloading)
        XCTAssertEqual(
            makePreloadPlayer(currentIndex: 2, repeatMode: .all).nextSongForPreloading?.id,
            "one"
        )
    }

    func testPreloadSkipsRepeatOneAndInvalidQueuePositions() {
        XCTAssertNil(makePreloadPlayer(repeatMode: .one).nextSongForPreloading)
        let invalid = makePreloadPlayer(currentIndex: 3)
        XCTAssertNil(invalid.nextSongForPreloading)
    }

    // MARK: - Queue Shuffling

    private func makeShuffleSong(
        _ id: String,
        album: String,
        artist: String
    ) -> SubsonicSong {
        SubsonicSong(
            id: id,
            title: id,
            album: album,
            artist: artist,
            duration: 180,
            albumArtist: artist
        )
    }

    private func makeShufflePlayer() -> Player {
        let player = Player()
        player.queue = [
            makeShuffleSong("a1", album: "A", artist: "Artist A"),
            makeShuffleSong("a2", album: "A", artist: "Artist A"),
            makeShuffleSong("b1", album: "B", artist: "Artist B"),
            makeShuffleSong("b2", album: "B", artist: "Artist B"),
            makeShuffleSong("c1", album: "C", artist: "Artist C"),
            makeShuffleSong("c2", album: "C", artist: "Artist C")
        ]
        player.currentIndex = 0
        return player
    }

    func testModeCanBeSelectedBeforeShuffleIsEnabled() {
        let player = makeShufflePlayer()
        player.setShuffleMode(.albums)

        XCTAssertFalse(player.shuffle)
        XCTAssertEqual(player.shuffleMode, .albums)
    }

    func testAlbumShuffleKeepsAlbumTracksContiguousAndRestoresQueue() {
        let player = makeShufflePlayer()
        let original = player.queue.map(\.id)
        player.setShuffleMode(.albums)
        player.setShuffleEnabled(true)

        XCTAssertTrue(player.shuffle)
        XCTAssertEqual(player.currentSong?.id, "a1")
        assertContiguous(player.queue, where: { $0.album == "B" })
        assertContiguous(player.queue, where: { $0.album == "C" })

        player.setShuffleEnabled(false)
        XCTAssertFalse(player.shuffle)
        XCTAssertEqual(player.queue.map(\.id), original)
    }

    func testGroupShuffleKeepsArtistTracksContiguous() {
        let player = makeShufflePlayer()
        player.setShuffleMode(.groups)
        player.setShuffleEnabled(true)

        assertContiguous(player.queue, where: { $0.artist == "Artist B" })
        assertContiguous(player.queue, where: { $0.artist == "Artist C" })
    }

    func testRestoredShufflePreferenceAppliesWhenQueueLoads() {
        let player = Player()
        player.setShuffleEnabled(true)

        XCTAssertTrue(player.shufflePreferenceEnabled)
        XCTAssertFalse(player.shuffle)

        let songs = [
            makeShuffleSong("a1", album: "A", artist: "Artist A"),
            makeShuffleSong("b1", album: "B", artist: "Artist B"),
            makeShuffleSong("c1", album: "C", artist: "Artist C")
        ]
        player.setQueue(songs, autoPlay: false)

        XCTAssertTrue(player.shufflePreferenceEnabled)
        XCTAssertTrue(player.shuffle)
        XCTAssertEqual(player.queue.count, songs.count)
    }

    func testQueueContextSubtitleOnlyForAlbumOrPlaylist() {
        let player = Player()
        let song = makeSong("track1")
        let album = SubsonicAlbum(id: "alb1", title: "Test Album")
        let playlist = PlaylistSummary(id: "pl1", name: "Favorites 2026")
        let smart = SmartPlaylist(name: "Recently Played")

        player.setQueue([song], autoPlay: false, context: .album(album))
        XCTAssertNotNil(player.queueContextSubtitle)
        XCTAssertTrue(player.queueContextSubtitle?.contains("Test Album") == true)

        player.setQueue([song], autoPlay: false, context: .playlist(playlist))
        XCTAssertNotNil(player.queueContextSubtitle)
        XCTAssertTrue(player.queueContextSubtitle?.contains("Favorites 2026") == true)

        player.setQueue([song], autoPlay: false, context: .smartPlaylist(smart))
        XCTAssertNotNil(player.queueContextSubtitle)
        XCTAssertTrue(player.queueContextSubtitle?.contains("Recently Played") == true)

        player.setQueue([song], autoPlay: false, context: nil)
        XCTAssertNil(player.queueContextSubtitle)

        player.setQueue([], autoPlay: false, context: .album(album))
        XCTAssertNil(player.queueContextSubtitle)
    }

    func testQueueClearingResetsPlaybackContext() {
        let player = Player()
        let song = makeSong("track1")
        let album = SubsonicAlbum(id: "alb1", title: "Test Album")

        player.setQueue([song], autoPlay: false, context: .album(album))
        XCTAssertEqual(player.playbackContext, .album(album))

        player.setQueue([])
        XCTAssertNil(player.playbackContext)
        XCTAssertNil(player.queueContextSubtitle)
    }

    func testStartingPlaybackWithoutContextClearsPreviousContext() {
        let player = Player()
        let song1 = makeSong("track1")
        let song2 = makeSong("track2")
        let album = SubsonicAlbum(id: "alb1", title: "Test Album")

        player.setQueue([song1], autoPlay: false, context: .album(album))
        XCTAssertEqual(player.playbackContext, .album(album))

        player.setQueue([song2], autoPlay: false)
        XCTAssertNil(player.playbackContext)
        XCTAssertNil(player.queueContextSubtitle)
    }

    func testShufflePreservesDuplicateTracks() {
        let player = Player()
        let songA = makeSong("songA")
        let songB = makeSong("songB")
        player.queue = [songA, songB, songA]
        player.currentIndex = 0

        player.toggleShuffle()

        XCTAssertTrue(player.shuffle)
        XCTAssertEqual(player.queue.count, 3)
        XCTAssertEqual(player.queue.filter { $0.id == "songA" }.count, 2)
        XCTAssertEqual(player.queue.filter { $0.id == "songB" }.count, 1)
        XCTAssertEqual(player.queue.first?.id, "songA")

        player.toggleShuffle()
        XCTAssertFalse(player.shuffle)
        XCTAssertEqual(player.queue.count, 3)
    }

    func testMoveAndRemoveTrackExactCurrentIndexWithDuplicateSongIDs() {
        let player = Player()
        let dup = makeSong("dup")
        let other = makeSong("other")
        player.queue = [dup, other, dup]
        player.currentIndex = 2

        player.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        XCTAssertEqual(player.queue.map(\.id), ["other", "dup", "dup"])
        XCTAssertEqual(player.currentIndex, 2)

        player.removeBatch(at: IndexSet([0, 2]))
        XCTAssertEqual(player.queue.map(\.id), ["dup"])
        XCTAssertEqual(player.currentIndex, 0)
    }

    func testShuffledInsertAndRemoveMirrorOriginalQueue() {
        let player = makeShufflePlayer()
        player.setShuffleEnabled(true)
        let added = makeShuffleSong("d1", album: "D", artist: "Artist D")
        player.insert([added], at: 1)
        let removedID = player.queue[2].id
        player.remove(at: 2)

        player.setShuffleEnabled(false)
        XCTAssertTrue(player.queue.contains(where: { $0.id == "d1" }))
        XCTAssertFalse(player.queue.contains(where: { $0.id == removedID }))
    }

    private func assertContiguous(
        _ songs: [SubsonicSong],
        where predicate: (SubsonicSong) -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let indices = songs.indices.filter { predicate(songs[$0]) }
        XCTAssertGreaterThan(indices.count, 1, file: file, line: line)
        XCTAssertEqual(indices, Array(indices.first!...indices.last!), file: file, line: line)
    }
}
