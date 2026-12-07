import SwiftUI
import NavidromeClient

struct SongDetailView: View {
    let song: SubsonicSong
    @Environment(AppState.self) private var app

    private var isDownloading: Bool { app.downloadingSongIDs.contains(song.id) }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                CoverArtView(coverArt: song.coverArt, size: 200)
                VStack(spacing: 4) {
                    Text(song.displayTitle).font(.title.bold()).multilineTextAlignment(.center)
                    if let artistId = song.artistId, let artistName = song.artist {
                        Button {
                            app.openArtistInLibrary(Artist(id: artistId, name: artistName))
                        } label: {
                            Text(artistName).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .hoverBrighten()
                    }
                    if let albumId = song.albumId, let albumName = song.album {
                        Button {
                            app.openAlbumInLibrary(SubsonicAlbum(id: albumId, album: albumName))
                        } label: {
                            Text(albumName).foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .hoverBrighten()
                    }
                }
                HStack(spacing: 12) {
                    Button {
                        app.play(song)
                    } label: {
                        Label("Play".localized, systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!app.isPlayable(song))
                    if isDownloading {
                        Button {
                            app.cancelSongDownload(song)
                        } label: {
                            ProgressView().controlSize(.small).frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .help("Cancel Download".localized)
                    } else {
                        Button {
                            if app.isCached(song) {
                                Task { await app.removeFromCache(song) }
                            } else {
                                app.cacheSong(song)
                            }
                        } label: {
                            Label(
                                (app.isCached(song) ? "Downloaded" : "Download").localized,
                                systemImage: app.isCached(song) ? "checkmark.circle.fill" : "arrow.down.circle"
                            )
                        }
                        .buttonStyle(.bordered)
                        .disabled(app.isOfflineSession && !app.isCached(song))
                    }
                }

                metadataGrid
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var metadataGrid: some View {
        SongMetadataGrid(song: song)
            .frame(maxWidth: 620)
    }
}

private struct SongMetadataGrid: View {
    let song: SubsonicSong

    private var rows: [(label: String, value: String?)] {
        [
            ("Album", song.album),
            ("Artist", song.artist),
            ("Album Artist", song.resolvedAlbumArtist),
            ("Composer", song.resolvedComposer),
            ("Year", song.year.map(String.init)),
            ("Genre", song.genre),
            ("Bitrate", song.bitRate.map { "\($0) kbps" }),
            ("Format", song.suffix?.uppercased()),
            ("Duration", song.duration.map { Player.format(seconds: Double($0)) }),
            ("Track Number", song.track.map(String.init)),
            ("Disc Number", song.discNumber.map(String.init)),
            ("Size", song.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }),
            ("Plays", song.playCount.map(String.init)),
            ("Path", song.path),
            ("MusicBrainz ID", song.musicBrainzId)
        ]
    }

    var body: some View {
        let items = rows
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: 16) {
            ForEach(0..<items.count, id: \.self) { idx in
                let row = items[idx]
                if let value = row.value {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.label.localized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(value)
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}