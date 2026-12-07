import XCTest
import NavidromeClient
@testable import Klopydrome

@MainActor
final class FeaturedArtistsTests: XCTestCase {
    func testSplitsCommaSeparatedArtistsIntoSeparateFeaturedArtists() {
        let library = LibraryCache()
        let song = SubsonicSong(
            id: "s1",
            title: "Track 1",
            artist: "Artist Beta, Artist Alpha",
            coverArt: "cover-1"
        )

        let featured = PlaylistDetailView.featuredArtists(from: [song], library: library)

        XCTAssertEqual(featured.map(\.name), ["Artist Alpha", "Artist Beta"])
        XCTAssertEqual(featured.map(\.trackCount), [1, 1])
    }

    func testUsesOpenSubsonicArtistsArrayWithoutDuplicatingAndAggregatesCounts() {
        let library = LibraryCache()
        let a1 = Artist(id: "art-1", name: "Artist A", coverArt: "art-cover-1")
        let a2 = Artist(id: "art-2", name: "Artist B", coverArt: "art-cover-2")

        let collabSong = SubsonicSong(
            id: "s1",
            title: "Collab",
            artist: "Artist A, Artist B",
            coverArt: "song-cover-1",
            artists: [a1, a2]
        )
        let soloSong = SubsonicSong(
            id: "s2",
            title: "Solo",
            artist: "Artist A",
            coverArt: "song-cover-2",
            artistId: "art-1"
        )

        let featured = PlaylistDetailView.featuredArtists(from: [collabSong, soloSong], library: library)

        XCTAssertEqual(featured.count, 2)
        XCTAssertEqual(featured[0].id, "art-1")
        XCTAssertEqual(featured[0].name, "Artist A")
        XCTAssertEqual(featured[0].trackCount, 2)
        XCTAssertEqual(featured[0].coverArt, "art-cover-1")

        XCTAssertEqual(featured[1].id, "art-2")
        XCTAssertEqual(featured[1].name, "Artist B")
        XCTAssertEqual(featured[1].trackCount, 1)
        XCTAssertEqual(featured[1].coverArt, "art-cover-2")
    }

    func testArtistLookupPreservesLocalizedCaseInsensitiveMatching() {
        let library = LibraryCache()
        library.artistIndexes = [
            ArtistIndex(name: "S", artist: [Artist(id: "artist-strasse", name: "Straße")])
        ]
        let song = SubsonicSong(id: "s1", title: "Track", artist: "STRASSE")

        let parsed = SongCollaborators.parse(from: song, library: library)

        XCTAssertEqual(parsed.map(\.id), ["artist-strasse"])
    }
}
