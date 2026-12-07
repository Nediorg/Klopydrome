import SwiftUI
import NavidromeClient

struct PlaylistDetailView: View {
    let playlist: PlaylistSummary
    @Environment(AppState.self) var app

    @State var confirmingDelete = false
    @State var isPreparingPlayback = false

    @State var selection = SongRowSelection()
    @State var filterText = ""
    @State private var scrollState = PlaylistScrollState()
    @State private var showingCommentModal = false
    @State private var commentHovered = false
    @State var sortOption: PlaylistTrackSort = .playlistOrder
    @State var sortAscending: Bool = true
    @State var cachedFilteredIndexedRows: [(playlistIndex: Int, song: SubsonicSong)] = []
    @State var cachedFilteredRows: [SubsonicSong] = []
    @State var cachedAllIdentifiedSongs: [PlaylistIndexedSong] = []
    @State var cachedAllRowIDs: [String] = []
    @State var cachedFeaturedArtists: [PlaylistFeaturedArtist] = []
    @State var featuredArtistsTask: Task<Void, Never>?
    @State var featuredArtistsGeneration = 0
    @State private var filterDebounceTask: Task<Void, Never>?
    @State var listVersion = 0
    @State var reorderSequence = 0

    private struct LoadID: Hashable {
        let playlistID: String
        let isConnected: Bool
        let isOfflineSession: Bool
        let sessionGeneration: Int
    }

    private var state: PlaylistLoadState? { app.playlistLoadState(for: playlist) }
    var rows: [SubsonicSong] { state?.songs ?? [] }
    var loading: Bool {
        guard let state else { return true }
        if state.isLoading { return true }
        return state.phase == .idle && state.songs.isEmpty && (app.isConnecting || app.isLaunching)
    }
    var isSyncing: Bool { state?.isSyncing ?? false }
    var loadError: String? { state?.error }

    private var topBar: some View {
        PlaylistTopBar(
            scrollState: scrollState,
            detail: (currentDetail.displayName, isSyncing),
            filter: ($filterText, filterText.isEmpty ? nil : (cachedFilteredIndexedRows.count, rows.count)),
            sort: ($sortOption, $sortAscending)
        )
    }

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header(currentDetail)
                        .padding(.bottom, 28)
                    if let loadError, !rows.isEmpty {
                        inlineErrorNotice(loadError)
                            .padding(.bottom, 16)
                    }

                    if rows.isEmpty && loading {
                        SkeletonSongList(count: 10, showAlbum: true)
                            .padding(.leading, -22)
                            .padding(.trailing, 26)
                    } else if rows.isEmpty, let loadError {
                        DetailUnavailableView(message: loadError) {
                            app.loadPlaylistIfNeeded(currentDetail.summary, forceReload: true)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                        .padding(.bottom, 60)
                    } else if cachedFilteredRows.isEmpty && !filterText.isEmpty {
                        ContentUnavailableView(
                            "Nothing Found".localized,
                            systemImage: "magnifyingglass",
                            description: Text("Try changing your query.".localized)
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    } else if rows.isEmpty {
                        if currentDetail.isSmart {
                            ContentUnavailableView {
                                Label("No Matches".localized, systemImage: "gearshape")
                            } description: {
                                Text("There are no songs matching the rules for this smart playlist yet.".localized)
                            } actions: {
                                Button("Edit Rules".localized) {
                                    app.openSmartPlaylistEditor(server: ServerSmartPlaylist(summary: currentDetail.summary))
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(app.isOfflineSession)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        } else {
                            ContentUnavailableView(
                                "No Songs".localized,
                                systemImage: "music.note.list"
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        }
                    } else {
                        let filtered = cachedFilteredRows
                        let currentID = currentSongID
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(cachedAllIdentifiedSongs) { item in
                                let rowSelected = selection.isSelected(item.id)
                                SongRow(
                                    song: item.song,
                                    index: item.displayIndex,
                                    showAlbum: true,
                                    isCurrentOverride: currentID == item.song.id,
                                    playlist: currentDetail.summary,
                                    playlistIndex: item.playlistIndex,
                                    onPlay: { rowIndex in
                                        app.play(filtered, at: rowIndex, context: .playlist(playlist))
                                    },
                                    isSelected: rowSelected,
                                    selectionVersion: rowSelected ? selection.version : 0,
                                    resolveSelection: {
                                        selection.selectedItems(from: cachedAllIdentifiedSongs).map(\.song)
                                    },
                                    resolveSelectedPlaylistIndices: {
                                        selection.selectedItems(from: cachedAllIdentifiedSongs).map(\.playlistIndex)
                                    },
                                    onSelect: {
                                        selection.toggle(item.id, orderedRowIDs: cachedAllRowIDs)
                                    },
                                    listVersion: listVersion,
                                    enableBuiltInDrag: false
                                )
                                .equatable()
                            }
                            if isReorderingEnabled {
                                Color.clear
                                    .frame(height: 16)
                                    .contentShape(Rectangle())
                            }
                        }
                        .trackDraggable(isEnabled: !cachedAllIdentifiedSongs.isEmpty) { localPoint, boundsHeight in
                            playlistDragItem(at: localPoint, boundsHeight: boundsHeight)
                        }
                        .modifier(PlaylistContainerDropModifier(
                            isEnabled: isReorderingEnabled,
                            rowCount: cachedAllIdentifiedSongs.count,
                            rowHeight: 46,
                            onDropAtRowIndex: { targetDisplayIndex, payload in
                                let targetPlaylistIndex = targetDisplayIndex < cachedAllIdentifiedSongs.count
                                    ? cachedAllIdentifiedSongs[targetDisplayIndex].playlistIndex
                                    : rows.count
                                handlePlaylistReorder(payload, toIndex: targetPlaylistIndex)
                            }
                        ))
                        .padding(.leading, -22)
                        .padding(.trailing, 26)
                        if filterText.isEmpty && cachedFeaturedArtists.count >= 2 {
                            featuredArtistsSection
                                .padding(.top, isReorderingEnabled ? 8 : 24)
                        }
                    }
                }
                .padding(.horizontal, 36)
                .padding(.top, 36)
                .padding(.bottom, 24)
                .background(alignment: .top) {
                    if #unavailable(macOS 15.0) {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: PlaylistScrollOffsetKey.self,
                                value: proxy.frame(in: .named("playlistScrollSpace")).minY
                            )
                        }
                        .frame(height: 0)
                    }
                }
            }
            .modifier(PlaylistScrollHeaderObserver(scrollState: scrollState))

            topBar
                .zIndex(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .refreshable {
            await app.reloadPlaylist(playlist)
        }
        .task(id: LoadID(
            playlistID: playlist.id,
            isConnected: app.isConnected,
            isOfflineSession: app.isOfflineSession,
            sessionGeneration: app.sessionGeneration
        )) {
            app.loadPlaylistIfNeeded(playlist)
            rebuildDerivedRows(rebuildArtists: true)
        }
        .id(playlist.id)
        .onDisappear {
            filterDebounceTask?.cancel()
            featuredArtistsTask?.cancel()
            app.cancelPlaylistTask(for: playlist.id)
        }
        .onChange(of: state == nil) { _, isNil in
            if isNil {
                app.loadPlaylistIfNeeded(playlist)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .foregroundRefreshRequested)) { _ in
            if state == nil {
                app.loadPlaylistIfNeeded(playlist)
            }
        }
        .onChange(of: rows) { oldRows, updated in
            if oldRows.map(\.id) != updated.map(\.id) {
                selection.clear()
            }
            rebuildDerivedRows(rebuildArtists: true)
        }
        .onChange(of: sortOption) { _, _ in
            rebuildDerivedRows(rebuildArtists: false)
        }
        .onChange(of: sortAscending) { _, _ in
            rebuildDerivedRows(rebuildArtists: false)
        }
        .onChange(of: filterText) { _, newValue in
            filterDebounceTask?.cancel()
            if newValue.isEmpty {
                applyFilteredRowsChange()
                return
            }
            filterDebounceTask = Task {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                applyFilteredRowsChange()
            }
        }
        .confirmationDialog(
            L10n.format("format.playlist.delete.confirmation", playlist.displayName),
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete".localized, role: .destructive) {
                delete(currentDetail)
            }
            Button("Cancel".localized, role: .cancel) {}
        }
        .sheet(isPresented: $showingCommentModal) {
            PlaylistCommentModal(
                title: currentDetail.displayName,
                comment: currentDetail.comment ?? "",
                onDismiss: { showingCommentModal = false }
            )
        }
    }
}

// MARK: - Header & Metadata

extension PlaylistDetailView {
    var sortedIndexedRows: [(playlistIndex: Int, song: SubsonicSong)] {
        let base = rows.enumerated().map { (playlistIndex: $0.offset, song: $0.element) }
        guard sortOption != .playlistOrder else {
            return sortAscending ? base : base.reversed()
        }

        return base.sorted { lhs, rhs in
            let result: ComparisonResult
            switch sortOption {
            case .title:
                result = lhs.song.displayTitle.localizedCaseInsensitiveCompare(rhs.song.displayTitle)
            case .artist:
                result = (lhs.song.artist ?? "").localizedCaseInsensitiveCompare(rhs.song.artist ?? "")
            case .album:
                result = (lhs.song.album ?? "").localizedCaseInsensitiveCompare(rhs.song.album ?? "")
            case .duration:
                result = NSNumber(value: lhs.song.duration ?? 0).compare(NSNumber(value: rhs.song.duration ?? 0))
            case .rating:
                result = NSNumber(value: lhs.song.userRating ?? 0).compare(NSNumber(value: rhs.song.userRating ?? 0))
            case .playCount:
                result = NSNumber(value: lhs.song.playCount ?? 0).compare(NSNumber(value: rhs.song.playCount ?? 0))
            case .added:
                result = (lhs.song.created ?? "").compare(rhs.song.created ?? "")
            case .playlistOrder:
                result = .orderedSame
            }
            if result == .orderedSame {
                return lhs.playlistIndex < rhs.playlistIndex
            }
            return sortAscending ? (result == .orderedAscending) : (result == .orderedDescending)
        }
    }

    var isReorderingEnabled: Bool {
        !currentDetail.isSmart &&
        app.canEditPlaylist(currentDetail.summary) &&
        filterText.isEmpty &&
        sortOption == .playlistOrder &&
        sortAscending &&
        !app.isOfflineSession
    }

    var currentDetail: PlaylistDetail {
        state?.detail ?? PlaylistDetail(summary: playlist)
    }

    func header(_ detail: PlaylistDetail) -> some View {
        let trimmedComment = detail.comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasComment = !trimmedComment.isEmpty

        return HStack(alignment: .top, spacing: 24) {
            QuickLookCover(coverArt: detail.coverArt, title: detail.displayName)
                .frame(width: 220, height: 220)
                .help("Quick Look artwork".localized)
                .accessibilityLabel("Artwork Preview".localized)
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        SelectableHeaderText(
                            text: detail.displayName,
                            font: SelectableHeaderText.font(for: .largeTitle, weight: .semibold),
                            color: .labelColor
                        )
                        kindLine(detail)
                        if detail.isSmart {
                            editRulesButton(detail)
                        }
                        metaRow(detail)
                    }
                    if hasComment {
                        commentButton(title: detail.displayName, comment: trimmedComment)
                    }
                }
                .offset(y: -6)
                Spacer(minLength: 0)
                actionRow(detail)
            }
            .frame(minHeight: 220)
            Spacer()
        }
    }

    func editRulesButton(_ detail: PlaylistDetail) -> some View {
        Button {
            app.openSmartPlaylistEditor(server: ServerSmartPlaylist(summary: detail.summary))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "gearshape.fill")
                    .font(.caption2.weight(.semibold))
                Text("Edit Rules".localized)
                    .font(.callout.bold())
            }
            .foregroundStyle(AMColor.accent)
            .padding(.vertical, 1)
            .contentShape(Rectangle())
            .hoverBrighten(amount: 0.15)
        }
        .buttonStyle(.plain)
        .disabled(app.isOfflineSession)
        .opacity(app.isOfflineSession ? 0.45 : 1)
    }

    func commentButton(title: String, comment: String) -> some View {
        Button {
            showingCommentModal = true
        } label: {
            Text(comment)
                .font(.callout)
                .foregroundStyle(commentHovered ? Color.primary : AMColor.secondaryText)
                .lineLimit(3)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { commentHovered = $0 }
    }

    func rebuildDerivedRows(rebuildArtists: Bool) {
        let filteredIndexed = computeFilteredIndexedRows()
        cachedFilteredIndexedRows = filteredIndexed
        cachedFilteredRows = filteredIndexed.map(\.song)
        cachedAllIdentifiedSongs = filteredIndexed.enumerated().map { displayIdx, item in
            PlaylistIndexedSong(
                displayIndex: displayIdx,
                playlistIndex: item.playlistIndex,
                song: item.song,
                id: "\(item.playlistIndex)_\(item.song.id)"
            )
        }
        let rowIDs = cachedAllIdentifiedSongs.map(\.id)
        cachedAllRowIDs = rowIDs
        selection.prune(validRowIDs: Set(rowIDs))
        listVersion &+= 1
        if rebuildArtists {
            scheduleFeaturedArtistsRebuild()
        }
    }

    func applyFilteredRowsChange() {
        rebuildDerivedRows(rebuildArtists: false)
    }

    private func computeFilteredIndexedRows() -> [(playlistIndex: Int, song: SubsonicSong)] {
        let sorted = sortedIndexedRows
        guard !filterText.isEmpty else { return sorted }
        let query = filterText.localizedLowercase
        return sorted.filter {
            $0.song.displayTitle.localizedLowercase.contains(query) ||
            ($0.song.artist?.localizedLowercase.contains(query) ?? false) ||
            ($0.song.album?.localizedLowercase.contains(query) ?? false)
        }
    }

    private var currentSongID: String? {
        app.player.currentSong?.id
    }
}
