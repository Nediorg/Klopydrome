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

    private var effectivePlaylist: PlaylistSummary? {
        if let playlist { return playlist }
        if song.id == app.player.currentSong?.id {
            return app.player.currentPlaylist
        }
        return nil
    }

    private var targets: [SubsonicSong] { selection.isEmpty ? [song] : selection }
    private var primaryCached: Bool {
        if targets.count > 1 {
            return targets.allSatisfy { app.isCached($0) }
        }
        return app.isCached(song)
    }
    private var primaryDownloading: Bool {
        if targets.count > 1 {
            return targets.allSatisfy { app.downloadingSongIDs.contains($0.id) }
        }
        return app.downloadingSongIDs.contains(song.id)
    }
    private var isPlayableOffline: Bool { targets.allSatisfy { app.isPlayable($0) } }

    var body: some View {
        if let onPlay {
            Button("Play".localized) { onPlay() }
                .disabled(!isPlayableOffline)
        }
        Button("Play Next".localized) { app.playNext(targets) }
            .disabled(!isPlayableOffline)
        Button("Play Later".localized) { app.playLater(targets) }
            .disabled(!isPlayableOffline)
        Divider()
        AddToPlaylistMenu(app: app, songs: targets)
        if let targetPlaylist = effectivePlaylist,
           !(targetPlaylist.isReadonly ?? false),
           !targetPlaylist.isSmart {
            Button(role: .destructive) {
                guard app.confirmOfflineAction() else { return }
                Task {
                    await app.removeSong(song, from: targetPlaylist, at: playlistIndex)
                }
            } label: {
                Label("Remove from Playlist".localized, systemImage: "trash")
            }
        }
        Button((app.isStarred(song) ? "Unstar" : "Star").localized) {
            guard app.confirmOfflineAction() else { return }
            targets.forEach { app.toggleStar($0, skipOfflineConfirm: true) }
        }
        if primaryDownloading {
            Button("Cancel Download".localized) {
                targets.forEach { app.cancelSongDownload($0) }
            }
        } else {
            Button((primaryCached ? "Delete Download" : "Download").localized) {
                if primaryCached {
                    targets.forEach { song in Task { await app.removeFromCache(song) } }
                } else {
                    app.cacheSongs(targets)
                }
            }
            .disabled(app.isOfflineSession && !primaryCached)
        }
        Button("Save File As…".localized) { app.downloadTrack(song) }
            .disabled(app.isOfflineSession && !primaryCached)
        Menu("Rate".localized) {
            ForEach(1...5, id: \.self) { star in
                Button("\(star) \(Pluralized.star(star))") {
                    guard app.confirmOfflineAction() else { return }
                    targets.forEach {
                        app.setRating(
                            star == app.effectiveRating(for: $0) ? 0 : star,
                            for: $0,
                            skipOfflineConfirm: true
                        )
                    }
                }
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
            if let targetPlaylist = effectivePlaylist {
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
            let parts = [song.displayTitle, song.artist, song.album].compactMap { $0 }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(parts.joined(separator: " — "), forType: .string)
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
