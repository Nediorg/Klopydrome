import SwiftUI
import NavidromeClient

struct MainView: View {
    @Environment(AppState.self) var app
    @AppStorage("debugShowPlayerState") private var debugShowPlayerState = false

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
        .overlay(alignment: .topTrailing) {
            if debugShowPlayerState {
                MiniPlayerDebugOverlay(app: app)
                    .padding(.top, 60)
            }
        }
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
        .sheet(item: $app.inspectingSong) { song in
            SongInfoSheet(
                song: song,
                onDismiss: {
                    app.inspectingSong = nil
                }
            )
        }
        .inWindowModal(isPresented: $app.isCommandPalettePresented, alignment: .top, topPadding: 64) {
            CommandPaletteView(onDismiss: {
                app.isCommandPalettePresented = false
            })
        }
    }
}

struct DetailColumn: View {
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

struct DetailView: View {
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

struct MinimalScrubber: View {
    @Environment(AppState.self) private var app
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let isLCDHovered: Bool
    var onHover: ((Bool) -> Void)?
    var onScrubbingChanged: ((Bool) -> Void)?
    var onTimeWidthsChanged: ((CGFloat, CGFloat) -> Void)?
    private var trackHeight: CGFloat { isLCDHovered ? 5 : 3 }
    private var hitHeight: CGFloat { isLCDHovered ? 18 : 12 }

    @State private var dragProgress: CGFloat?
    @State private var elapsedWidth: CGFloat = 0
    @State private var remainingWidth: CGFloat = 0

    private var isLoading: Bool {
        app.player.isBuffering || app.player.isLoading
    }

    private var trackDuration: Double { app.player.trackDuration }

    private var trackProgress: CGFloat {
        guard trackDuration > 0 else { return 0 }
        if let dragProgress { return dragProgress }
        return CGFloat(min(max(app.player.currentTime / trackDuration, 0), 1))
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .bottom) {
                Color.clear
                    .allowsHitTesting(false)
                content(width: width)
                    .allowsHitTesting(false)

                if isLCDHovered {
                    HStack {
                        Text(app.player.formattedCurrentTime())
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
                                elapsedWidth = newWidth
                                onTimeWidthsChanged?(newWidth, remainingWidth)
                            }
                        Spacer(minLength: 0)
                        Text(app.player.formattedRemainingTime())
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
                                remainingWidth = newWidth
                                onTimeWidthsChanged?(elapsedWidth, newWidth)
                            }
                    }
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(AMColor.secondaryText)
                    .padding(.leading, PlayerLCDMetrics.timeHorizontalPadding)
                    .padding(.trailing, max(0, PlayerLCDMetrics.timeHorizontalPadding - 2))
                    .padding(.bottom, trackHeight)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                Color.clear
                    .frame(width: width, height: hitHeight)
                    .contentShape(Rectangle())
                    .overlay {
                        InteractiveSliderTrack(
                            onDragStarted: {
                                guard trackDuration > 0, width > 0 else { return }
                                onScrubbingChanged?(true)
                                if dragProgress == nil {
                                    app.player.beginScrub()
                                }
                            },
                            onDragChanged: { ratio in
                                guard trackDuration > 0, width > 0 else { return }
                                dragProgress = ratio
                                app.player.scrub(to: Double(ratio) * trackDuration)
                            },
                            onDragEnded: { ratio in
                                guard trackDuration > 0, width > 0 else {
                                    onScrubbingChanged?(false)
                                    return
                                }
                                app.player.endScrub(at: Double(ratio) * trackDuration)
                                dragProgress = nil
                                onScrubbingChanged?(false)
                            },
                            onHoverChanged: { hovering in
                                onHover?(hovering)
                            },
                            calculateProgress: { point, size in
                                scrubberProgress(pointX: point.x, width: size.width)
                            }
                        )
                    }
                    .focusable()
                    .onKeyPress(.leftArrow) {
                        guard app.player.trackDuration > 0 else { return .ignored }
                        app.player.seek(to: max(app.player.currentTime - 10, 0))
                        return .handled
                    }
                    .onKeyPress(.rightArrow) {
                        guard app.player.trackDuration > 0 else { return .ignored }
                        app.player.seek(to: min(app.player.currentTime + 10, app.player.trackDuration))
                        return .handled
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Playback position".localized)
                    .accessibilityValue(app.player.formattedCurrentTime())
                    .accessibilityAdjustableAction { direction in
                        guard app.player.trackDuration > 0 else { return }
                        let step = direction == .increment ? 10.0 : -10.0
                        app.player.seek(to: min(max(app.player.currentTime + step, 0), app.player.trackDuration))
                    }
            }
        }
    }

    private func content(width: CGFloat) -> some View {
        let increased = colorSchemeContrast == .increased
        return ZStack(alignment: .bottomLeading) {
            Rectangle()
                .fill(Color.primary.opacity(increased ? 0.30 : (isLCDHovered ? 0.20 : 0.13)))
                .frame(height: trackHeight)
                .overlay(alignment: .center) {
                    Rectangle()
                        .stroke(Color.primary.opacity(increased ? 0.45 : 0.18), lineWidth: 1)
                }

            if isLoading {
                SweepBar(width: width, trackHeight: trackHeight)
            }

            Rectangle()
                .fill(Color.secondary.opacity(increased ? 0.95 : (isLCDHovered ? 0.85 : 0.65)))
                .frame(height: trackHeight)
                .scaleEffect(x: trackProgress, anchor: .leading)

            marker(width: width)
        }
        .frame(width: width, height: trackHeight)
        .clipped()
    }

    private func marker(width: CGFloat) -> some View {
        Rectangle()
            .fill(Color.secondary.opacity(isLCDHovered ? 0.90 : 0.65))
            .overlay {
                Rectangle()
                    .stroke(Color.primary.opacity(0.32), lineWidth: 1)
            }
            .frame(width: isLCDHovered ? 5 : 4,
                   height: trackHeight + (isLCDHovered ? 6 : 4))
            .opacity(isLCDHovered ? 1 : 0)
            .offset(x: trackProgress * width - (isLCDHovered ? 2.5 : 2))
    }

    private func scrubberProgress(pointX: CGFloat, width: CGFloat) -> CGFloat {
        let deadzone: CGFloat = 5.0
        guard width > deadzone else { return 0 }
        if pointX <= deadzone { return 0 }
        let effectiveX = pointX - deadzone
        let effectiveWidth = width - deadzone
        return min(max(effectiveX / effectiveWidth, 0), 1)
    }
}

struct SweepBar: View {
    let width: CGFloat
    let trackHeight: CGFloat

    private let cycleSeconds: Double = 1.3

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !Motion.enabled)) { context in
            let offsetFraction: CGFloat = {
                guard Motion.enabled else { return 0.25 }
                let t = context.date.timeIntervalSinceReferenceDate
                let phase = t.truncatingRemainder(dividingBy: cycleSeconds) / cycleSeconds
                return -0.5 + CGFloat(phase) * 1.65
            }()

            Rectangle()
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: AMColor.accent.opacity(0), location: 0),
                            .init(color: AMColor.accent.opacity(0.9), location: 0.5),
                            .init(color: AMColor.accent.opacity(0), location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: max(16, width * 0.45), height: trackHeight)
                .offset(x: offsetFraction * width)
        }
    }
}
