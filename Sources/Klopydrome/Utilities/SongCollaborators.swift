import Foundation
import NavidromeClient

enum SongCollaborators {
    struct ArtistLookupSnapshot: Sendable {
        let byLowerName: [String: Artist]

        @MainActor
        init(library: LibraryCache) {
            var map: [String: Artist] = [:]
            for index in library.artistIndexes {
                for artist in index.artist ?? [] {
                    let key = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: .current)
                    if !key.isEmpty, map[key] == nil {
                        map[key] = artist
                    }
                }
            }
            for artist in library.favoritesArtists {
                let key = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: .current)
                if !key.isEmpty, map[key] == nil {
                    map[key] = artist
                }
            }
            self.byLowerName = map
        }

        nonisolated func findArtist(named name: String) -> Artist? {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: .current)
            guard !trimmed.isEmpty else { return nil }
            return byLowerName[trimmed]
        }
    }

    @MainActor
    static func parse(from song: SubsonicSong, library: LibraryCache) -> [Artist] {
        parse(from: song, snapshot: ArtistLookupSnapshot(library: library))
    }

    nonisolated static func parse(from song: SubsonicSong, snapshot: ArtistLookupSnapshot) -> [Artist] {
        var resolved: [Artist] = []
        var seen = Set<String>()

        func appendArtist(_ artist: Artist) {
            let key = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: .current)
            guard !key.isEmpty, !seen.contains(key) else { return }
            seen.insert(key)
            resolved.append(artist)
        }

        if let artists = song.artists, !artists.isEmpty {
            for artist in artists {
                appendArtist(artist)
            }
        }

        if let raw = song.artist, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var text = raw
            let delimiters = [" feat. ", " Feat. ", " ft. ", " Ft. ", " & ", ", ", " / ", " vs. ", " vs "]
            for delim in delimiters {
                text = text.replacingOccurrences(of: delim, with: "\u{1F}")
            }
            let names = text.components(separatedBy: "\u{1F}")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            for name in names {
                if let matched = snapshot.findArtist(named: name) {
                    appendArtist(matched)
                } else if names.count == 1, let artistId = song.artistId {
                    appendArtist(Artist(id: artistId, name: name))
                } else {
                    appendArtist(Artist(id: name, name: name))
                }
            }
        }

        if resolved.isEmpty, let artistId = song.artistId, let name = song.artist {
            appendArtist(Artist(id: artistId, name: name))
        }

        return resolved
    }
}
