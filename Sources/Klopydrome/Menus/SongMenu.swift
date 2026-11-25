import SwiftUI
import NavidromeClient

/// The component takes an explicit `AppState` (not `@Environment`) because the
/// Songs table hosts these menus inside an NSTableView where the SwiftUI
/// environment is not reliably resolved.
struct SongActionItems: View {
    let app: AppState
    let song: SubsonicSong
    var playlist: PlaylistSummary?
    var playlistIndex: Int?
    var selection: [SubsonicSong] = []
    var onPlay: (() -> Void)?

    var body: some View {
        let ctx = SongActionContext(
            app: app,
            song: song,
            selection: selection,
            playlist: playlist,
            playlistIndex: playlistIndex
        )
        if let onPlay {
            Button("Play".localized) { onPlay() }
                .disabled(!ctx.isPlayableOffline)
        }
        Button("Play Next".localized) { app.playNext(ctx.targets) }
            .disabled(!ctx.isPlayableOffline)
        Button("Play Later".localized) { app.playLater(ctx.targets) }
            .disabled(!ctx.isPlayableOffline)
        Divider()
        AddToPlaylistMenu(app: app, songs: ctx.targets)
        if let targetPlaylist = ctx.removablePlaylist {
            Button(role: .destructive) {
                ctx.removeFromPlaylist(targetPlaylist)
            } label: {
                Label("Remove from Playlist".localized, systemImage: "trash")
            }
        }
        Button((ctx.isStarred ? "Unstar" : "Star").localized) { ctx.toggleStar() }
        if ctx.primaryDownloading {
            Button("Cancel Download".localized) { ctx.cancelDownload() }
        } else {
            Button((ctx.primaryCached ? "Delete Download" : "Download").localized) { ctx.toggleDownload() }
                .disabled(app.isOfflineSession && !ctx.primaryCached)
        }
        Button("Save File As…".localized) { app.downloadTrack(song) }
            .disabled(app.isOfflineSession && !ctx.primaryCached)
        Menu("Rate".localized) {
            ForEach(1...5, id: \.self) { star in
                Button("\(star) \(Pluralized.star(star))") { ctx.rate(star) }
            }
        }

        Divider()
        Button {
            app.playStation(from: song)
        } label: {
            Label("Create Station".localized, systemImage: "dot.radiowaves.left.and.right")
        }
        .disabled(app.isOfflineSession)

        if let albumId = song.albumId {
            Button {
                app.openAlbumInLibrary(.nowPlayingSummary(from: song, albumID: albumId))
            } label: {
                Label("Show album in Library".localized, systemImage: "square.stack")
            }
        }
        CollaboratorsMenuItem(song: song, app: app)
        if playlist == nil {
            if let targetPlaylist = ctx.effectivePlaylist {
                Button {
                    app.openPlaylist(targetPlaylist)
                } label: {
                    Label("Go to Playlist".localized, systemImage: "music.note.list")
                }
            } else if case .smartPlaylist(let smart) = app.player.playbackContext {
                Button {
                    app.openSmartPlaylist(smart)
                } label: {
                    Label("Go to Playlist".localized, systemImage: "gearshape")
                }
            }
        }

        Divider()
        Button {
            app.inspectSong(song)
        } label: {
            Label("Get Info…".localized, systemImage: "info.circle")
        }
        Button {
            ctx.copySummary()
        } label: {
            Label("Copy".localized, systemImage: "doc.on.doc")
        }
        Button("Share…".localized) {
            app.presentShare(ShareTarget(entityID: song.id, title: song.displayTitle, kind: .song))
        }
    }
}

private struct CollaboratorsMenuItem: View {
    let song: SubsonicSong
    let app: AppState

    var body: some View {
        let collaborators = SongCollaborators.parse(from: song, library: app.library)
        if collaborators.count > 1 {
            Menu {
                ForEach(collaborators, id: \.name) { artist in
                    Button(artist.name) {
                        app.openArtistInLibrary(artist)
                    }
                }
            } label: {
                Label("Go to Artist".localized, systemImage: "music.mic")
            }
        } else if let singleArtist = collaborators.first {
            Button {
                app.openArtistInLibrary(singleArtist)
            } label: {
                Label("Go to Artist".localized, systemImage: "music.mic")
            }
        }
    }
}

enum SongCollaborators {
    @MainActor
    static func parse(from song: SubsonicSong, library: LibraryCache) -> [Artist] {
        var resolved: [Artist] = []
        var seen = Set<String>()

        func appendArtist(_ artist: Artist) {
            let key = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
                if let matched = library.findArtist(named: name) {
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
