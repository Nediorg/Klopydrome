import SwiftUI
import NavidromeClient

struct MainView: View {
    @Environment(AppState.self) var app

    @State var showDownloads = false
    @State var isMiniPlayerVisible = false
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var app = app
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(
                    min: LayoutMetrics.sidebarIdealWidth,
                    ideal: LayoutMetrics.sidebarIdealWidth,
                    max: LayoutMetrics.sidebarMaxWidth
                )
        } detail: {
            DetailColumn(
                showDownloads: $showDownloads,
                isMiniPlayerVisible: isMiniPlayerVisible
            )
            .navigationSplitViewColumnWidth(
                min: LayoutMetrics.detailColumnMinWidth,
                ideal: 750,
                max: .infinity
            )
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar { }
        .background(AMColor.background)
        .onReceive(NotificationCenter.default.publisher(for: .miniPlayerDidOpen)) { _ in
            isMiniPlayerVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .miniPlayerDidClose)) { _ in
            isMiniPlayerVisible = false
        }
        .sheet(item: $app.playlistModalRequest) { request in
            CreatePlaylistModal(
                songs: request.songs,
                existing: request.existing,
                onSaved: {
                    request.onSaved?()
                },
                onDismiss: {
                    app.playlistModalRequest = nil
                }
            )
        }
        .sheet(item: $app.editingSmartPlaylist) { target in
            SmartPlaylistEditorView(
                server: target.server,
                onDismiss: {
                    app.editingSmartPlaylist = nil
                }
            )
        }
        .sheet(item: $app.shareTarget) { target in
            ShareSheet(target: target)
        }
        .sheet(isPresented: $app.isAddingServer) {
            ServerConnectionSheet()
        }
        .sheet(item: $app.ssoReauthTarget) { target in
            SSOWebAuthSheet(
                serverURL: target.url,
                profileID: target.profileID
            ) { credentials in
                try await app.connectWithSSO(
                    url: target.url.absoluteString,
                    credentials: credentials,
                    allowInsecureHTTP: target.allowInsecureHTTP,
                    profileName: target.profileName,
                    profileID: target.profileID,
                    mutationFlushPolicy: .prompt(.offlineDisabled)
                )
            }
        }
        .sheet(item: $app.inspectingSong) { song in
            SongInfoSheet(
                song: song,
                onDismiss: {
                    app.inspectingSong = nil
                }
            )
        }
        .overlay {
            if app.isCommandPalettePresented {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                ZStack(alignment: .top) {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .onTapGesture { app.isCommandPalettePresented = false }

                    Button("") { app.isCommandPalettePresented = false }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                    CommandPaletteView(onDismiss: {
                        app.isCommandPalettePresented = false
                    })
                    .background(.regularMaterial, in: shape)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    }
                    .contentShape(shape)
                    .onTapGesture {}
                    .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
                    .padding(.top, 72)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.14), value: app.isCommandPalettePresented)
    }
}

private struct DetailColumn: View {
    @Environment(AppState.self) private var app
    @Binding var showDownloads: Bool
    var isMiniPlayerVisible: Bool

    var body: some View {
        ZStack(alignment: .trailing) {
            DetailView()
                .id(app.sessionGeneration)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if app.queuePanelVisible {
                PlayerPanelView()
                    .transition(.move(edge: .trailing))
                    .zIndex(2)
            }
        }
            .safeAreaInset(edge: .top, spacing: 0) {
                PlayerHeaderBar(
                    showDownloads: $showDownloads,
                    isMiniPlayerVisible: isMiniPlayerVisible
                )
            }
            .ignoresSafeArea(edges: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AMColor.background)
            .onKeyPress(.escape) {
                if app.queuePanelVisible {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                        app.queuePanelVisible = false
                    }
                    return .handled
                }
                return .ignored
            }
    }
}

private struct DetailView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("")
            .background(AMColor.background)
    }

    @ViewBuilder
    private var content: some View {
        if app.activeProfile == nil && !app.isOfflineSession {
            ContentUnavailableView {
                Label("No Servers".localized, systemImage: "server.rack")
            } description: {
                Text("Connect a media server".localized)
            } actions: {
                Button("Add Server".localized) {
                    app.isAddingServer = true
                }
                .buttonStyle(.borderless)
                .foregroundStyle(AMColor.accent)
            }
        } else if let current = app.nav.history.last {
            switch current {
            case .album(let album):
                AlbumDetailView(album: album).id(album.id)
            case .playlist(let playlist):
                PlaylistDetailView(playlist: playlist).id(playlist.id)
            case .artist(let artist):
                ArtistDetailView(artist: artist).id(artist.id)
            case .song(let song):
                SongDetailView(song: song).id(song.id)
            case .genre(let genreName):
                GenreDetailView(genreName: genreName).id(genreName)
            }
        } else if let playlist = app.nav.selectedPlaylist {
            PlaylistDetailView(playlist: playlist).id(playlist.id)
        } else {
            switch app.nav.selected {
            case .home: HomeView()
            case .playlists: PlaylistsView()
            case .recentlyAdded: AlbumGridView(config: .recentlyAdded)
            case .songs: SongsView()
            case .artists: ArtistsView()
            case .albums: AlbumGridView(config: .albums)
            case .genres: GenresView()
            case .favorites: FavoritesView()
            case .search: SearchResultsView(query: app.nav.searchQuery.trimmingCharacters(in: .whitespaces))
            }
        }
    }
}
