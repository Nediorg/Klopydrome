import NavidromeClient
import SwiftUI

struct OfflineHomeView: View {
    @Environment(AppState.self) private var app
    @State private var cachedOfflineArtists: [Artist] = []

    private var resolvedArtists: [Artist] {
        if !cachedOfflineArtists.isEmpty { return cachedOfflineArtists }
        let fromIndexes = app.library.artistIndexes.flatMap { $0.artist ?? [] }
        return fromIndexes.isEmpty ? app.offlineArtists(from: app.downloadedSongs) : fromIndexes
    }

    var body: some View {
        let albums = app.playableAlbums(app.library.albums)
        let songs = app.downloadedSongs
        let artists = resolvedArtists
        let playlists = app.library.playlists
        let isAllEmpty = albums.isEmpty && songs.isEmpty && artists.isEmpty && playlists.isEmpty

        ZStack {
            AMColor.background.ignoresSafeArea()
            if isAllEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 28) {
                        if !albums.isEmpty {
                            ExpandableAlbumShelf(albums: albums, showsYear: true)
                        }
                        if !songs.isEmpty {
                            CompactSongsSection(
                                title: "Songs".localized,
                                titleFont: .title2.bold(),
                                songs: songs,
                                subtitle: { $0.artist }
                            )
                        }
                        if !artists.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Artists".localized).font(.title2.bold())
                                HorizontalShelf {
                                    ForEach(artists) { ArtistTile(artist: $0) }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        if !playlists.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Playlists".localized).font(.title2.bold())
                                HorizontalShelf {
                                    ForEach(playlists) { playlist in
                                        Button { app.openPlaylist(playlist) } label: {
                                            PlaylistTile(playlist: playlist, width: 165)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                }
                .scrollClipDisabled()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { reloadOfflineArtists() }
        .onChange(of: app.downloadedSongs) { _, _ in reloadOfflineArtists() }
        .onChange(of: app.library.artistIndexes) { _, _ in reloadOfflineArtists() }
        .refreshable {
            guard !app.isManualOffline, !app.isAuthError else { return }
            _ = await app.triggerImmediateProbe(silent: false)
        }
    }

    private func reloadOfflineArtists() {
        let fromIndexes = app.library.artistIndexes.flatMap { $0.artist ?? [] }
        cachedOfflineArtists = fromIndexes.isEmpty ? app.offlineArtists(from: app.downloadedSongs) : fromIndexes
    }

    private var emptyState: some View {
        let title: String = {
            switch app.offlineReason {
            case .authRequired: return "Authentication".localized
            case .noNetwork: return "No Network".localized
            case .serverUnreachable: return "Server Offline".localized
            case .manual, .none: return "No Saved Music".localized
            }
        }()
        let icon: String = {
            switch app.offlineReason {
            case .authRequired: return "exclamationmark.triangle"
            case .noNetwork: return "wifi.slash"
            case .serverUnreachable: return "exclamationmark.icloud"
            case .manual, .none: return "arrow.down.circle"
            }
        }()
        let description = app.isAuthError
            ? (app.serverConfig.authMode == .sso
                ? "Session expired. Sign in again.".localized
                : "Authentication failed. Check your username and password.".localized)
            : "Songs and albums will appear here after you download them while online.".localized

        return ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(description)
        } actions: {
            if app.isAuthError {
                Button("Sign In".localized) { app.signInForAuthFailure() }
                    .buttonStyle(.borderedProminent)
            } else if !app.isManualOffline && !app.serverConfig.effectiveForceOfflineMode {
                Button("Retry".localized) {
                    Task { _ = await app.triggerImmediateProbe(silent: false) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .emptyStatePinnedToTop()
    }
}
