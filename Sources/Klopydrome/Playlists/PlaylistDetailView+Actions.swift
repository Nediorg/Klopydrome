import SwiftUI
import NavidromeClient
import Foundation

extension PlaylistDetailView {

    func inlineErrorNotice(_ error: String) -> some View {
        DetailInlineErrorBanner(message: error) {
            app.loadPlaylistIfNeeded(playlist, forceReload: true)
        }
    }

    func startPlayback(shuffled: Bool) async {
        isPreparingPlayback = true
        defer { isPreparingPlayback = false }
        if shuffled {
            await app.playShuffled(playlist)
        } else {
            await app.play(playlist)
        }
    }

    func remove(at index: Int, from detail: PlaylistDetail) {
        guard app.confirmOfflineAction() else { return }
        Task {
            await app.removeSongFromPlaylist(playlistID: detail.id, at: index)
        }
    }

    func delete(_ detail: PlaylistDetail) {
        guard app.confirmOfflineAction() else { return }
        Task {
            await app.deletePlaylist(detail.summary)
        }
    }

    func kindLine(_ detail: PlaylistDetail) -> some View {
        var parts: [String] = []
        parts.append(detail.isSmart ? "Smart Playlist".localized : "Playlist".localized)
        if detail.isPublic == true { parts.append("Public".localized) }
        return Text(parts.joined(separator: " · "))
            .font(.title2.weight(.regular))
            .foregroundStyle(.secondary)
    }

    func metaRow(_ detail: PlaylistDetail) -> some View {
        var parts: [String] = []
        let count = detail.songCount ?? rows.count
        parts.append("\(count) \(Pluralized.song(count))")
        if let duration = detail.duration {
            parts.append(Player.format(seconds: Double(duration)))
        }
        return SelectableHeaderText(
            text: parts.joined(separator: " · "),
            font: SelectableHeaderText.font(for: .callout, weight: .bold),
            color: AMColor.secondaryNSColor
        )
    }

    func actionRow(_ detail: PlaylistDetail) -> some View {
        HStack(spacing: 10) {
            ActionPill(
                title: "Play".localized,
                systemImage: "play.fill",
                filled: true
            ) {
                Task { await startPlayback(shuffled: false) }
            }
            .disabled(isPreparingPlayback || (app.isOfflineSession && playableSongs.isEmpty))

            ActionPill(
                title: "Shuffle".localized,
                systemImage: "shuffle",
                filled: true
            ) {
                Task { await startPlayback(shuffled: true) }
            }
            .disabled(isPreparingPlayback || (app.isOfflineSession && playableSongs.isEmpty))

            Spacer()
            HStack(spacing: 8) {
                if isSyncing {
                    ProgressView()
                        .controlSize(.small)
                        .help("Syncing with server…".localized)
                        .transition(.opacity)
                }
                RoundFavoriteButton(isStarred: app.isFollowed(detail.summary)) {
                    app.toggleFollow(detail.summary)
                }
                RoundEllipsisMenu {
                    PlaylistContextMenuItems(
                        playlist: detail.summary,
                        onRename: {
                            app.openCreatePlaylist(existing: detail.summary) {
                                app.invalidatePlaylistDetail(for: playlist.id)
                                app.loadPlaylistIfNeeded(playlist, forceReload: true)
                            }
                        },
                        onEditRules: {
                            guard detail.isSmart else { return }
                            app.openSmartPlaylistEditor(server: ServerSmartPlaylist(summary: detail.summary))
                        },
                        onDelete: { confirmingDelete = true }
                    )
                }
                .help("Playlist Actions".localized)
            }
            .animation(.easeInOut(duration: 0.2), value: isSyncing)
        }
    }

    func computeFeaturedArtists() -> [PlaylistFeaturedArtist] {
        Self.featuredArtists(from: rows, library: app.library)
    }

    static func featuredArtists(
        from songs: [SubsonicSong],
        library: LibraryCache
    ) -> [PlaylistFeaturedArtist] {
        var counts: [String: (id: String, name: String, coverArt: String?, count: Int)] = [:]
        for song in songs {
            let collaborators = SongCollaborators.parse(from: song, library: library)
            for artist in collaborators {
                let name = artist.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let key = name.lowercased()
                let cover = artist.coverArt ?? song.coverArt
                if let existing = counts[key] {
                    counts[key] = (existing.id, existing.name, existing.coverArt ?? cover, existing.count + 1)
                } else {
                    counts[key] = (artist.id, name, cover, 1)
                }
            }
        }
        let list = counts.values.map {
            PlaylistFeaturedArtist(id: $0.id, name: $0.name, coverArt: $0.coverArt, trackCount: $0.count)
        }
        return list.sorted {
            if $0.trackCount != $1.trackCount {
                return $0.trackCount > $1.trackCount
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    var featuredArtistsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Featured Artists".localized)
                .font(.title3.weight(.bold))

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 20) {
                    ForEach(cachedFeaturedArtists.prefix(20)) { featured in
                        ArtistTile(
                            artist: Artist(id: featured.id, name: featured.name, coverArt: featured.coverArt),
                            size: 88,
                            coverArt: featured.coverArt
                        )
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(.top, 24)
        .padding(.bottom, 16)
    }

    static func reorderedDestination(from fromIndex: Int, to toIndex: Int, count: Int) -> Int? {
        guard fromIndex >= 0, fromIndex < count else { return nil }
        let clampedTo = min(max(toIndex, 0), count)
        guard fromIndex != clampedTo, fromIndex + 1 != clampedTo else { return nil }
        return fromIndex < clampedTo ? clampedTo - 1 : clampedTo
    }

    func handlePlaylistReorder(_ payload: TrackDragPayload, toIndex: Int) {
        if case .playlistTrack(let pID, let fromIndex, _) = payload.kind, pID == currentDetail.id {
            guard var currentState = app.playlistLoadStates[currentDetail.id] else { return }
            let originalSongs = currentState.songs
            guard let destination = Self.reorderedDestination(
                from: fromIndex,
                to: toIndex,
                count: originalSongs.count
            ) else { return }

            var updatedSongs = originalSongs
            let song = updatedSongs.remove(at: fromIndex)
            updatedSongs.insert(song, at: destination)
            currentState.songs = updatedSongs
            app.playlistLoadStates[currentDetail.id] = currentState

            Task {
                do {
                    try await app.movePlaylistTrack(
                        playlistId: currentDetail.id,
                        fromIndex: fromIndex,
                        toIndex: destination
                    )
                } catch {
                    if var revertState = app.playlistLoadStates[currentDetail.id] {
                        revertState.songs = originalSongs
                        app.playlistLoadStates[currentDetail.id] = revertState
                    }
                }
            }
            return
        }

        guard !currentDetail.isSmart, app.canEditPlaylist(currentDetail.summary) else { return }
        let targetPlaylist = currentDetail.summary
        Task {
            let songs = await app.resolveSongs(for: payload)
            guard !songs.isEmpty else { return }
            await app.addSongsCheckingDuplicates(songs, to: targetPlaylist)
        }
    }
}

struct PlaylistRowReorderModifier: ViewModifier {
    let isEnabled: Bool
    let onDrop: (TrackDragPayload) -> Void

    @State private var isTargeted = false

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .dropDestination(for: TrackDragPayload.self) { items, _ in
                    guard let payload = items.first else { return false }
                    onDrop(payload)
                    return true
                } isTargeted: { targeted in
                    isTargeted = targeted
                }
                .overlay(alignment: .top) {
                    if isTargeted {
                        Rectangle()
                            .fill(AMColor.accent)
                            .frame(height: 2)
                            .padding(.horizontal, 4)
                    }
                }
        } else {
            content
        }
    }
}

struct PlaylistCommentModal: View {
    let title: String
    let comment: String
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                Text(title)
                    .font(.title3.bold())
                    .lineLimit(2)
                Spacer()
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close".localized)
                .accessibilityLabel("Close".localized)
            }

            ScrollView {
                Text(comment)
                    .font(.body)
                    .foregroundStyle(Color.primary)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 260)

            HStack {
                Spacer()
                Button("Close".localized) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

enum PlaylistTrackSort: String, CaseIterable, Identifiable {
    case playlistOrder = "Playlist Order"
    case title = "Title"
    case artist = "Artist"
    case album = "Album"
    case duration = "Duration"
    case rating = "Rating"
    case playCount = "Plays"
    case added = "Date Added"

    var id: String { rawValue }

    var label: String { rawValue }
}

struct PlaylistIndexedSong: Identifiable {
    let displayIndex: Int
    let playlistIndex: Int
    let song: SubsonicSong
    let id: String
}

struct PlaylistFeaturedArtist: Identifiable {
    let id: String
    let name: String
    let coverArt: String?
    let trackCount: Int
}
