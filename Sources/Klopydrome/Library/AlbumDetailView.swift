import SwiftUI
import NavidromeClient

struct AlbumDetailView: View {
    private struct LoadID: Hashable {
        let albumID: String
        let offlineSession: Bool
    }

    let album: SubsonicAlbum
    @Environment(AppState.self) private var app

    @State private var detail: AlbumDetail?
    @State private var albumInfo: AlbumInfoPayload?
    @State private var cachedNotesText: String?
    @State private var isNotesExpanded = false
    @State private var loading = true
    @State private var isSyncing = false
    @State private var selection = SongRowSelection()
    @State private var cachedGroups: [(disc: Int, songs: [SubsonicSong])] = []
    @State private var cachedOrderedSongs: [SubsonicSong] = []
    @State private var cachedIndexByID: [String: Int] = [:]
    @State private var cachedIsCompilation = false
    @State private var cachedTotalDuration = 0
    @State private var cachedIsLossless = false
    @State private var listVersion = 0

    private var songs: [SubsonicSong] { detail?.song ?? [] }

    @State private var loadError: String?
    @State private var showInfoSheet = false

    var body: some View {
        let currentDetail = displayedDetail
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                header(currentDetail, orderedSongs: cachedOrderedSongs)
                if songs.isEmpty && loading {
                    skeletonRows
                        .padding(.leading, -22)
                        .padding(.trailing, 26)
                } else if songs.isEmpty, let loadError {
                    emptyErrorState(loadError)
                } else {
                    if let loadError {
                        inlineErrorNotice(loadError)
                    }
                    AlbumTrackListSection(
                        album: album,
                        detail: currentDetail,
                        groups: cachedGroups,
                        orderedSongs: cachedOrderedSongs,
                        indexByID: cachedIndexByID,
                        isCompilation: cachedIsCompilation,
                        totalDuration: cachedTotalDuration,
                        app: app,
                        selection: $selection,
                        createdDate: createdDate,
                        listVersion: listVersion
                    )
                }
                if let notes = cachedNotesText, !notes.isEmpty {
                    albumNotesSection(notes)
                }
                if let artistId = currentDetail.artistId ?? album.artistId,
                   let name = currentDetail.artist ?? album.artist, !artistId.isEmpty {
                    MoreByArtist(artistId: artistId, artistName: name, excludingAlbumID: album.id)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 36)
            .padding(.top, 36)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .refreshable {
            await load(forceReload: true)
        }
        .task(id: LoadID(albumID: album.id, offlineSession: app.isOfflineSession)) {
            await load()
        }
        .sheet(isPresented: $showInfoSheet) {
            AlbumInfoSheet(
                album: album,
                detail: currentDetail,
                songs: cachedOrderedSongs
            ) {
                showInfoSheet = false
            }
        }
    }

    private func setDetail(_ next: AlbumDetail?) {
        detail = next
        rebuildTrackCache(next?.song ?? [])
    }

    private func rebuildTrackCache(_ list: [SubsonicSong]) {
        let grouped = Dictionary(grouping: list, by: { $0.discNumber ?? 1 })
        let groups = grouped.keys.sorted().map { disc in
            (disc: disc, songs: grouped[disc]!.sorted { ($0.track ?? 0) < ($1.track ?? 0) })
        }
        let ordered = groups.flatMap(\.songs)
        cachedGroups = groups
        cachedOrderedSongs = ordered
        cachedIndexByID = Dictionary(
            ordered.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        cachedIsCompilation = Set(list.compactMap(\.artist)).count > 1
        cachedTotalDuration = list.reduce(0) { $0 + ($1.duration ?? 0) }
        cachedIsLossless = list.contains { PlaybackFormat.isLossless($0.suffix) }
        listVersion &+= 1
    }

    private var displayedDetail: AlbumDetail {
        detail ?? AlbumDetail(
            id: album.id,
            name: album.title ?? album.album ?? album.name,
            artist: album.artist,
            artistId: album.artistId,
            coverArt: album.coverArt,
            songCount: album.songCount,
            duration: album.duration,
            created: album.created,
            year: album.year,
            genre: album.genre,
            starred: album.starred
        )
    }

    private var skeletonRows: some View {
        SkeletonSongList(count: 10, showAlbum: false, showsArtist: false)
    }

    private func header(_ detail: AlbumDetail, orderedSongs: [SubsonicSong]) -> some View {
        HStack(alignment: .top, spacing: 24) {
            QuickLookCover(coverArt: detail.coverArt, title: detail.displayName)
                .frame(width: 220, height: 220)
                .help("Quick Look artwork".localized)
                .accessibilityLabel("Artwork Preview".localized)
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    SelectableHeaderText(
                        text: detail.displayName,
                        font: SelectableHeaderText.font(for: .largeTitle, weight: .semibold),
                        color: .labelColor
                    )
                    artistLink(detail)
                    metaRow(detail)
                }
                .offset(y: -6)
                Spacer(minLength: 0)
                actionRow(orderedSongs: orderedSongs)
            }
            .frame(minHeight: 220)
            Spacer()
        }
    }

    @ViewBuilder
    private func artistLink(_ detail: AlbumDetail) -> some View {
        let artist = detail.artist ?? album.artist ?? ""
        let artistId = detail.artistId ?? album.artistId ?? ""
        if !artistId.isEmpty {
            AlbumArtistLink(artist: artist, artistId: artistId)
        } else if !artist.isEmpty {
            SelectableHeaderText(
                text: artist,
                font: SelectableHeaderText.font(for: .title2),
                color: .labelColor
            )
        }
    }

    private func metaRow(_ detail: AlbumDetail) -> some View {
        var parts: [String] = []
        if let type = detail.formattedReleaseType, !type.isEmpty,
           type.localizedCaseInsensitiveCompare("Album") != .orderedSame {
            parts.append(type)
        }
        if let genre = detail.genre, !genre.isEmpty { parts.append(genre) }
        if let year = detail.year { parts.append(String(year)) }
        if !songs.isEmpty {
            parts.append("\(songs.count) \(Pluralized.song(songs.count)) · \(Player.format(seconds: Double(cachedTotalDuration)))")
        } else if let count = detail.songCount {
            parts.append("\(count) \(Pluralized.song(count))")
        }
        if cachedIsLossless {
            parts.append("Lossless")
        }
        return SelectableHeaderText(
            text: parts.joined(separator: " · "),
            font: SelectableHeaderText.font(for: .callout, weight: .bold),
            color: AMColor.secondaryNSColor
        )
    }

    private func actionRow(orderedSongs: [SubsonicSong]) -> some View {
        let hasPlayable = orderedSongs.contains { app.isPlayable($0) }
        return HStack(spacing: 10) {
            ActionPill(title: "Play".localized, systemImage: "play.fill", filled: true) {
                app.play(orderedSongs, at: 0, context: .album(album))
            }
            .disabled(!hasPlayable)
            ActionPill(title: "Shuffle".localized, systemImage: "shuffle", filled: true) {
                app.playShuffled(orderedSongs, context: .album(album))
            }
            .disabled(!hasPlayable)
            Spacer()
            HStack(spacing: 8) {
                if isSyncing {
                    ProgressView()
                        .controlSize(.small)
                        .help("Syncing with server…".localized)
                        .transition(.opacity)
                }
                RoundFavoriteButton(isStarred: app.isStarred(album)) {
                    app.toggleStar(album)
                }
                RoundEllipsisMenu {
                    AlbumContextMenuItems(album: album, onShowInfo: { showInfoSheet = true })
                }
                .help("Album Actions".localized)
            }
            .animation(.easeInOut(duration: 0.2), value: isSyncing)
        }
    }

}

// MARK: - Album Track List Section

private struct AlbumArtistLink: View {
    let artist: String
    let artistId: String
    @Environment(AppState.self) private var app
    @State private var hovered = false

    var body: some View {
        SelectableHeaderText(
            text: artist,
            font: SelectableHeaderText.font(for: .title2),
            color: .controlAccentColor,
            onClick: {
                app.openArtistInLibrary(Artist(id: artistId, name: artist))
            }
        )
        .brightness(hovered ? 0.15 : 0)
        .onHover { hovered = $0 }
    }
}

private struct AlbumTrackListSection: View {
    let album: SubsonicAlbum
    let detail: AlbumDetail
    let groups: [(disc: Int, songs: [SubsonicSong])]
    let orderedSongs: [SubsonicSong]
    let indexByID: [String: Int]
    let isCompilation: Bool
    let totalDuration: Int
    let app: AppState
    @Binding var selection: SongRowSelection
    let createdDate: String?
    let listVersion: Int

    private func playTrack(globalIndex: Int) {
        app.play(orderedSongs, at: globalIndex, context: .album(album))
    }

    var body: some View {
        let currentID = app.player.currentSong?.id
        let showDiscHeaders = groups.count > 1

        VStack(alignment: .leading, spacing: 16) {
            LazyVStack(spacing: 0) {
                ForEach(groups, id: \.disc) { group in
                    if showDiscHeaders {
                        let subtitle = detail.discTitle(for: group.disc)
                        let discHeader: String = {
                            if let subtitle, !subtitle.isEmpty {
                                return String(format: "Disc %d: \"%@\"".localized, group.disc, subtitle)
                            } else {
                                return String(format: "Disc %d".localized, group.disc)
                            }
                        }()
                        Text(discHeader)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 30)
                            .padding(.trailing, 8)
                            .padding(.vertical, 6)
                    }
                    ForEach(group.songs, id: \.id) { song in
                        let globalIndex = indexByID[song.id] ?? 0
                        let displayIndex: Int = song.track.flatMap { $0 > 0 ? $0 - 1 : nil } ?? globalIndex
                        let isDifferent = song.artist != nil &&
                            song.artist?.localizedCaseInsensitiveCompare(detail.artist ?? "") != .orderedSame
                        let rowShowsArtist = isCompilation || isDifferent
                        let rowSelected = selection.isSelected(song.id)
                        SongRow(
                            song: song,
                            index: displayIndex,
                            showAlbum: false,
                            showsArtist: rowShowsArtist,
                            isCurrentOverride: currentID == song.id,
                            onPlay: { _ in playTrack(globalIndex: globalIndex) },
                            isSelected: rowSelected,
                            selectionVersion: rowSelected ? selection.version : 0,
                            resolveSelection: { selection.selectedSongs(from: orderedSongs) },
                            onSelect: { selection.toggle(song.id, allSongs: orderedSongs) },
                            listVersion: listVersion
                        )
                        .equatable()
                    }
                    if showDiscHeaders && group.disc != groups.last?.disc {
                        Color.clear.frame(height: 3)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, -22)
            .padding(.trailing, 26)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(orderedSongs.count) \(Pluralized.song(orderedSongs.count)) · \(Player.format(seconds: Double(totalDuration)))")
                if let created = createdDate {
                    Text(created)
                }
            }
            .font(.callout)
            .foregroundStyle(AMColor.secondaryText)
            .padding(.top, 4)
        }
    }
}

// MARK: - Load & Helpers

extension AlbumDetailView {
    func emptyErrorState(_ error: String) -> some View {
        DetailUnavailableView(message: error) {
            Task { await load() }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
        .padding(.bottom, 60)
    }

    func inlineErrorNotice(_ error: String) -> some View {
        DetailInlineErrorBanner(message: error) {
            Task { await load() }
        }
    }

    var createdDate: String? {
        SubsonicDate.longDate(detail?.created)
    }

    func load(forceReload: Bool = false) async {
        let albumID = album.id
        loadError = nil

        if app.isOfflineSession {
            await loadOffline(albumID: albumID)
            return
        }

        if !forceReload {
            _ = await applyCachedAlbumDetail(albumID: albumID)
        }

        await fetchOnlineAlbumDetail(albumID: albumID)
    }

    private func loadOffline(albumID: String) async {
        loading = true
        defer {
            if !Task.isCancelled { loading = false }
        }
        let offline = await app.offlineAlbumDetail(for: albumID)
        if !Task.isCancelled {
            setDetail(offline)
        }
    }

    private func applyCachedAlbumDetail(albumID: String) async -> Bool {
        guard let cached = await app.cachedAlbumDetail(for: albumID) else { return false }
        guard !Task.isCancelled else { return false }
        setDetail(cached)
        loading = false
        return true
    }

    private func fetchOnlineAlbumDetail(albumID: String) async {
        guard let client = app.client else {
            loading = false
            return
        }

        if detail == nil {
            loading = true
        }
        isSyncing = true
        defer {
            if !Task.isCancelled {
                loading = false
                isSyncing = false
            }
        }

        do {
            async let albumTask = client.getAlbum(id: albumID)
            async let infoTask: AlbumInfoPayload? = try? await client.getAlbumInfo2(id: albumID)
            let (loadedDetail, loadedInfo) = await (try albumTask, infoTask)
            guard !Task.isCancelled else { return }
            setDetail(loadedDetail)
            albumInfo = loadedInfo
            cachedNotesText = loadedInfo?.notes.flatMap { LastFMText.cleanOrNil($0, lastFmUrl: loadedInfo?.lastFmUrl) }
            await app.persistAlbumDetail(loadedDetail)
            await app.persistOfflineAlbumDetail(loadedDetail)
        } catch {
            guard !Task.isCancelled else { return }
            if detail == nil {
                setDetail(await app.offlineAlbumDetail(for: albumID))
            }
            loadError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func albumNotesSection(_ cleanedNotes: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("About Album".localized)
                .font(.title3.bold())

            VStack(alignment: .leading, spacing: 6) {
                LastFMText.markdownText(cleanedNotes)
                    .font(.callout)
                    .foregroundStyle(AMColor.secondaryText)
                    .lineSpacing(3)
                    .lineLimit(isNotesExpanded ? nil : 4)
                    .textSelection(.enabled)

                if cleanedNotes.count > 220 {
                    Button(isNotesExpanded ? "Less".localized : "More".localized) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isNotesExpanded.toggle()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
            }
        }
        .padding(.top, 4)
    }
}