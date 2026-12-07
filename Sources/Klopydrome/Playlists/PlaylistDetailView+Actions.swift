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
        let disabled = isPreparingPlayback || (app.isOfflineSession && playableSongs.isEmpty)
        return HStack(spacing: 10) {
            ActionPill(title: "Play".localized, systemImage: "play.fill", filled: true) {
                Task { await startPlayback(shuffled: false) }
            }
            .disabled(disabled)

            ActionPill(title: "Shuffle".localized, systemImage: "shuffle", filled: true) {
                Task { await startPlayback(shuffled: true) }
            }
            .disabled(disabled)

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

    var playableSongs: [SubsonicSong] {
        app.playableSongs(rows)
    }

    func scheduleFeaturedArtistsRebuild() {
        featuredArtistsTask?.cancel()
        featuredArtistsGeneration &+= 1
        let generation = featuredArtistsGeneration
        let rowsSnapshot = rows
        let catalogSnapshot = SongCollaborators.ArtistLookupSnapshot(library: app.library)
        featuredArtistsTask = Task.detached(priority: .utility) {
            let computed = Self.featuredArtists(from: rowsSnapshot, snapshot: catalogSnapshot)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled, featuredArtistsGeneration == generation else { return }
                cachedFeaturedArtists = computed
            }
        }
    }

    static func featuredArtists(
        from songs: [SubsonicSong],
        library: LibraryCache
    ) -> [PlaylistFeaturedArtist] {
        featuredArtists(from: songs, snapshot: SongCollaborators.ArtistLookupSnapshot(library: library))
    }

    nonisolated static func featuredArtists(
        from songs: [SubsonicSong],
        snapshot: SongCollaborators.ArtistLookupSnapshot
    ) -> [PlaylistFeaturedArtist] {
        var counts: [String: (id: String, name: String, coverArt: String?, count: Int)] = [:]
        for song in songs {
            let collaborators = SongCollaborators.parse(from: song, snapshot: snapshot)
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
            HorizontalShelf(spacing: 20) {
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
        .padding(.bottom, 16)
    }

    static func reorderedDestination(from fromIndex: Int, to toIndex: Int, count: Int) -> Int? {
        guard fromIndex >= 0, fromIndex < count else { return nil }
        let clampedTo = min(max(toIndex, 0), count)
        guard fromIndex != clampedTo, fromIndex + 1 != clampedTo else { return nil }
        return fromIndex < clampedTo ? clampedTo - 1 : clampedTo
    }

    func playlistDragItem(at localPoint: NSPoint, boundsHeight: CGFloat) -> (label: String, payload: TrackDragPayload)? {
        let topY = boundsHeight - localPoint.y
        let rowIndex = Int(floor(topY / 46.0))
        guard topY >= 0, rowIndex >= 0, rowIndex < cachedAllIdentifiedSongs.count else { return nil }
        let item = cachedAllIdentifiedSongs[rowIndex]
        if selection.isSelected(item.id) {
            let targets = selection.selectedItems(from: cachedAllIdentifiedSongs)
            if targets.count > 1 {
                let label = "\(targets.count) \(Pluralized.song(targets.count))"
                let payload = TrackDragPayload(
                    kind: .playlistTracks(
                        playlistID: currentDetail.id,
                        indices: targets.map(\.playlistIndex),
                        songIDs: targets.map(\.song.id)
                    )
                )
                return (label, payload)
            }
        }
        let info = app.exportInfo(for: item.song)
        let payload = TrackDragPayload.playlistTrack(
            playlistID: currentDetail.id,
            index: item.playlistIndex,
            songID: item.song.id,
            exportInfo: info
        )
        return (item.song.displayTitle, payload)
    }

    func handlePlaylistReorder(_ payload: TrackDragPayload, toIndex: Int) {
        if case .playlistTracks(let pID, _, _) = payload.kind, pID == currentDetail.id {
            return
        }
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
            reorderSequence &+= 1
            let sequence = reorderSequence
            let epoch = app.activeSessionEpoch

            Task {
                do {
                    try await app.movePlaylistTrack(
                        playlistId: currentDetail.id,
                        fromIndex: fromIndex,
                        toIndex: destination
                    )
                } catch {
                    guard app.activeSessionEpoch == epoch, reorderSequence == sequence else { return }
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
