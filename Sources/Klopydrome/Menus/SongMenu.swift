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
    var playlistIndices: [Int] = []
    var selection: [SubsonicSong] = []
    var onPlay: (() -> Void)?

    var body: some View {
        let resolvedIndices = playlistIndices.isEmpty ? (playlistIndex.map { [$0] } ?? []) : playlistIndices
        let ctx = SongActionContext(
            app: app,
            song: song,
            selection: selection,
            playlist: playlist,
            playlistIndices: resolvedIndices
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
            .disabled(app.isOfflineSession && !app.isCached(song))
        Menu("Rate".localized) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    ctx.rate(star)
                } label: {
                    if ctx.sharedRating == star {
                        Label("\(star) \(Pluralized.star(star))", systemImage: "checkmark")
                    } else {
                        Text("\(star) \(Pluralized.star(star))")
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
            if let targetPlaylist = ctx.effectivePlaylist {
                Button {
                    app.openPlaylist(targetPlaylist)
                } label: {
                    Label("Go to Playlist".localized, systemImage: "music.note.list")
                }
            } else if song.id == app.player.currentSong?.id,
                      case .smartPlaylist(let smart) = app.player.playbackContext {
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
        .disabled(app.isOfflineSession)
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
