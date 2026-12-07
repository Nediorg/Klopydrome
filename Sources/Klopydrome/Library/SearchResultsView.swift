import SwiftUI
import NavidromeClient

struct SearchResultsView: View {
    let query: String
    @Environment(AppState.self) private var app

    @State private var artists: [Artist] = []
    @State private var albums: [SubsonicAlbum] = []
    @State private var songs: [SubsonicSong] = []
    @State private var loading = true
    @State private var searchError: String?

    private var matchingPlaylists: [PlaylistSummary] {
        guard !query.isEmpty else { return [] }
        return app.library.playlists.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) ||
            ($0.comment?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        let playlists = matchingPlaylists
        let allEmpty = artists.isEmpty && albums.isEmpty && songs.isEmpty && playlists.isEmpty
        ZStack {
            AMColor.background.ignoresSafeArea()

            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if query.isEmpty {
                ContentUnavailableView(
                    "Find music".localized,
                    systemImage: "magnifyingglass",
                    description: Text("Enter a search to find artists, albums, and songs.".localized)
                )
                .emptyStatePinnedToTop()
            } else if let searchError, allEmpty {
                ContentUnavailableView {
                    Label("Connection Failed".localized, systemImage: "wifi.exclamationmark")
                } description: {
                    Text(searchError)
                } actions: {
                    Button("Retry".localized) {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .emptyStatePinnedToTop()
            } else if allEmpty {
                ContentUnavailableView(
                    "Nothing Found".localized,
                    systemImage: "magnifyingglass",
                    description: Text("Try changing the query or filter settings.".localized)
                )
                .emptyStatePinnedToTop()
            } else {
                let topItems = computeTopResultItems(matchingPlaylists: playlists)
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if !topItems.isEmpty {
                            topResultsSection(topItems)
                        }
                        if !songs.isEmpty {
                            songsSection
                        }
                        if !albums.isEmpty {
                            albumSection
                        }
                        if !artists.isEmpty {
                            artistSection
                        }
                        if !playlists.isEmpty {
                            playlistSection(playlists)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                }
                .scrollClipDisabled()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(app.sessionGeneration)|\(app.isOfflineSession)|\(app.nav.navVersion)|\(query)") { await load() }
    }
}

private enum SearchTopResultItem: Identifiable {
    case artist(Artist)
    case album(SubsonicAlbum)
    case playlist(PlaylistSummary)
    case song(SubsonicSong)

    var id: String {
        switch self {
        case .artist(let artist): return "a-\(artist.id)"
        case .album(let album): return "al-\(album.id)"
        case .playlist(let playlist): return "p-\(playlist.id)"
        case .song(let song): return "s-\(song.id)"
        }
    }
}

extension SearchResultsView {

    private func computeTopResultItems(matchingPlaylists: [PlaylistSummary]) -> [SearchTopResultItem] {
        var items: [SearchTopResultItem] = []

        if let artist = artists.first {
            items.append(.artist(artist))
        }
        if let album = albums.first {
            items.append(.album(album))
        }
        if let playlist = matchingPlaylists.first {
            items.append(.playlist(playlist))
        }

        for song in songs where items.count < 8 {
            items.append(.song(song))
        }

        if items.count < 8 {
            for album in albums.dropFirst() where items.count < 8 {
                items.append(.album(album))
            }
        }

        if items.count < 8 {
            for artist in artists.dropFirst() where items.count < 8 {
                items.append(.artist(artist))
            }
        }

        if items.count < 8 {
            for playlist in matchingPlaylists.dropFirst() where items.count < 8 {
                items.append(.playlist(playlist))
            }
        }

        return items
    }

    private func topResultsSection(_ topItems: [SearchTopResultItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Top Results".localized)

            ContentPillGrid {
                ForEach(topItems) { item in
                    switch item {
                    case .artist(let artist):
                        ArtistPillCard(artist: artist) {
                            app.openArtistInLibrary(artist)
                        }
                    case .album(let album):
                        AlbumPillCard(album: album) {
                            app.openAlbumInLibrary(album)
                        }
                    case .playlist(let playlist):
                        PlaylistPillCard(playlist: playlist) {
                            app.openPlaylist(playlist)
                        }
                    case .song(let song):
                        SongPillCard(song: song) {
                            app.play(song, in: songs)
                        }
                    }
                }
            }
        }
    }
}

extension SearchResultsView {
    private var songsSection: some View {
        CompactSongsSection(
            title: "Songs".localized,
            titleFont: .title3.bold(),
            songs: songs,
            subtitle: { $0.artist }
        )
    }
}

extension SearchResultsView {

    private var albumSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Albums".localized)
            HorizontalShelf {
                ForEach(albums) { album in
                    Button {
                        app.openAlbumInLibrary(album)
                    } label: {
                        AlbumCard(album: album)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var artistSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Artists".localized)
            HorizontalShelf {
                ForEach(artists) { artist in
                    ArtistTile(artist: artist)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func playlistSection(_ playlists: [PlaylistSummary]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Playlists".localized)
            HorizontalShelf {
                ForEach(playlists) { playlist in
                    Button {
                        app.openPlaylist(playlist)
                    } label: {
                        PlaylistTile(playlist: playlist, width: 165)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

// MARK: - Helpers
extension SearchResultsView {

    @ViewBuilder
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
    }

    private func load() async {
        loading = true
        searchError = nil
        defer {
            if !Task.isCancelled { loading = false }
        }
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            artists = []
            albums = []
            songs = []
            return
        }
        let epoch = app.activeSessionEpoch
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }

        if app.client == nil || app.isOfflineSession {
            await loadOfflineSearch(epoch: epoch)
            return
        }

        guard let client = app.client else { return }
        do {
            let result = try await client.search3(query: query)
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
            artists = result.artists
            albums  = result.albums
            songs   = result.songs
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
            artists = []
            albums  = []
            songs   = []
            searchError = error.localizedDescription
        }
    }

    private func loadOfflineSearch(epoch: UUID) async {
        if app.library.songs.isEmpty && !app.isManualOffline {
            await app.restoreCachedSongsIfNeeded()
            guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
        }
        let lower = query.lowercased()
        let allSongs = app.isManualOffline
            ? app.downloadedSongs
            : (app.library.songs.isEmpty ? app.downloadedSongs : app.library.songs)
        let allAlbums = app.playableAlbums(app.library.albums)
        let indexedArtists = app.library.artistIndexes.flatMap { $0.artist ?? [] }
        let allArtists = indexedArtists.isEmpty ? app.offlineArtists(from: app.downloadedSongs) : indexedArtists
        let (filteredSongs, filteredAlbums, filteredArtists) = await Task.detached(priority: .userInitiated) {
            let matchedSongs = allSongs.filter {
                $0.displayTitle.lowercased().contains(lower) ||
                ($0.artist?.lowercased().contains(lower) ?? false) ||
                ($0.album?.lowercased().contains(lower) ?? false)
            }
            let matchedAlbums = allAlbums.filter {
                $0.displayName.lowercased().contains(lower) ||
                ($0.artist?.lowercased().contains(lower) ?? false)
            }
            let matchedArtists = allArtists.filter {
                $0.name.lowercased().contains(lower)
            }
            return (matchedSongs, matchedAlbums, matchedArtists)
        }.value
        guard !Task.isCancelled, app.activeSessionEpoch == epoch else { return }
        songs = filteredSongs
        albums = filteredAlbums
        artists = filteredArtists
    }
}