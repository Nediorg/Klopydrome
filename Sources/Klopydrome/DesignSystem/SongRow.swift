import AppKit
import SwiftUI
import NavidromeClient

struct SongRow: View {
    let song: SubsonicSong
    var index: Int?
    var showAlbum = true
    var showsArtist = false
    var isCurrentOverride: Bool?
    var playlist: PlaylistSummary?
    var playlistIndex: Int?
    var extraActions: [SongMenuExtraAction] = []
    var onPlay: ((Int) -> Void)?
    var isSelected = false
    var selectionVersion: Int = 0
    var resolveSelection: (() -> [SubsonicSong])?
    var resolveSelectedPlaylistIndices: (() -> [Int])?
    var onSelect: (() -> Void)?
    var listVersion: Int = 0
    var enableBuiltInDrag = true

    @Environment(AppState.self) private var app
    @State private var hovering = false

    private var isCurrent: Bool { isCurrentOverride ?? (app.player.currentSong?.id == song.id) }
    private var fgPrimary: Color { isCurrent ? AMColor.accent : .primary }
    private var fgSecondary: Color { AMColor.secondaryText }
    private var isCurrentPlaying: Bool { isCurrent && app.player.isPlaying }
    private var isPlayableLocally: Bool { app.isPlayable(song) }
    private var isNarrow: Bool { !showAlbum && !showsArtist }
    private var rowCornerRadius: CGFloat { isNarrow ? 4 : 6 }

    private func resolveActionTargets() -> [SubsonicSong] {
        guard isSelected, let resolve = resolveSelection else { return [song] }
        let resolved = resolve()
        return resolved.count > 1 ? resolved : [song]
    }

    private func resolveActionPlaylistIndices() -> [Int] {
        guard isSelected, let resolve = resolveSelectedPlaylistIndices else {
            return playlistIndex.map { [$0] } ?? []
        }
        let resolved = resolve()
        return resolved.isEmpty ? (playlistIndex.map { [$0] } ?? []) : resolved
    }

    private func makeDragPayload() -> TrackDragPayload {
        let targets = resolveActionTargets()
        if targets.count == 1 {
            let info = app.exportInfo(for: song)
            if let playlist, let playlistIndex {
                return .playlistTrack(
                    playlistID: playlist.id,
                    index: playlistIndex,
                    songID: song.id,
                    exportInfo: info
                )
            }
            return .song(song.id, exportInfo: info)
        }
        if let playlist {
            return TrackDragPayload(
                kind: .playlistTracks(
                    playlistID: playlist.id,
                    indices: resolveActionPlaylistIndices(),
                    songIDs: targets.map(\.id)
                )
            )
        }
        return .songs(targets.map(\.id))
    }

    var body: some View {
        HStack(spacing: 6) {
            TrackFavoriteButton(song: song, app: app, isHovered: hovering, size: 16) {
                SongActionContext(app: app, song: song, selection: resolveActionTargets()).toggleStar()
            }

            HStack(spacing: 10) {
                leadingContent
                trailingContent
            }
            .padding(.leading, showAlbum ? 5 : 8)
            .padding(.trailing, 8)
            .padding(.vertical, isNarrow ? 2 : 5)
            .frame(height: isNarrow ? 26 : nil)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                        .fill(AMColor.sidebarSelection.opacity(0.55))
                } else if hovering {
                    RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if isPlayableLocally {
                    onPlay?(index ?? 0)
                }
            }
            .simultaneousGesture(TapGesture().onEnded { onSelect?() })
            .contextMenu {
                ForEach(extraActions, id: \.title) { extra in
                    Button(extra.title) { extra.action() }
                }
                SongActionItems(
                    app: app,
                    song: song,
                    playlist: playlist,
                    playlistIndex: playlistIndex,
                    playlistIndices: resolveActionPlaylistIndices(),
                    selection: resolveActionTargets(),
                    onPlay: onPlay.map { play in { play(index ?? 0) } }
                )
            }
        }
        .frame(height: showAlbum ? 46 : (showsArtist ? 40 : 32))
        .contentShape(Rectangle())
        .modifier(ConditionalTrackDraggable(
            isEnabled: enableBuiltInDrag,
            label: {
                let targets = resolveActionTargets()
                return targets.count > 1
                    ? "\(targets.count) \(Pluralized.song(targets.count))"
                    : song.displayTitle
            },
            payload: { makeDragPayload() }
        ))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(song.displayTitle), \(song.artist ?? "")")
        .accessibilityValue(isCurrentPlaying ? "Now Playing".localized : "")
        .opacity(isPlayableLocally ? 1.0 : 0.45)
        .scrollGatedHover($hovering)
        .animation(.snappy(duration: 0.12), value: isSelected)
    }

    @ViewBuilder
    private var leadingContent: some View {
        HStack(spacing: showAlbum ? 8 : 10) {
            if !showAlbum {
                ZStack {
                    if isCurrent {
                        if hovering {
                            Image(systemName: isCurrentPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(fgPrimary)
                        } else {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(fgPrimary)
                        }
                    } else if hovering && isPlayableLocally {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(fgPrimary)
                    } else if let index {
                        Text("\(index + 1)")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(fgSecondary)
                    }
                }
                .frame(width: 24, height: 24, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isCurrent {
                        app.player.togglePlayPause()
                    } else if isPlayableLocally {
                        onPlay?(index ?? 0)
                    }
                }
            }
            if showAlbum {
                ZStack {
                    CoverArtView(coverArt: song.coverArt, size: 36, cornerRadius: 4)
                    if isCurrent {
                        Color.black.opacity(0.35)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        Image(systemName: hovering ? (isCurrentPlaying ? "pause.fill" : "play.fill") : "speaker.wave.2.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white)
                    } else if hovering && isPlayableLocally {
                        Color.black.opacity(0.35)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isCurrent {
                        app.player.togglePlayPause()
                    } else if isPlayableLocally {
                        onPlay?(index ?? 0)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(song.displayTitle)
                        .font(AMFont.rowTitle)
                        .foregroundStyle(fgPrimary)
                        .lineLimit(1)
                    if song.isExplicit {
                        ExplicitBadge()
                    }
                }
                if showAlbum {
                    Text(song.displaySubtitle)
                        .font(AMFont.rowSubtitle)
                        .foregroundStyle(fgSecondary)
                        .lineLimit(1)
                } else if showsArtist, let artist = song.artist {
                    Text(artist)
                        .font(AMFont.rowSubtitle)
                        .foregroundStyle(fgSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
        }
    }

    @ViewBuilder
    private var trailingContent: some View {
        HStack(spacing: 10) {
            TrackDownloadButton(
                song: song,
                app: app,
                isHovered: hovering,
                style: .roundedCircle,
                size: isNarrow ? 16 : 18
            )
            if let duration = song.duration {
                Text(Player.format(seconds: Double(duration)))
                    .font((isNarrow ? Font.caption2 : Font.caption).monospacedDigit())
                    .foregroundStyle(fgSecondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            SongEllipsisMenu(
                song: song,
                selection: [song],
                resolveSelection: isSelected ? resolveSelection : nil,
                resolvePlaylistIndices: isSelected ? resolveSelectedPlaylistIndices : nil,
                foregroundStyle: .secondary,
                app: app,
                playlist: playlist,
                playlistIndex: playlistIndex,
                extraActions: extraActions,
                compact: isNarrow
            )
        }
    }
}

extension SongRow: Equatable {
    static func == (lhs: SongRow, rhs: SongRow) -> Bool {
        lhs.song.id == rhs.song.id
            && lhs.song.starred == rhs.song.starred
            && lhs.song.userRating == rhs.song.userRating
            && lhs.song.title == rhs.song.title
            && lhs.song.artist == rhs.song.artist
            && lhs.song.album == rhs.song.album
            && lhs.song.duration == rhs.song.duration
            && lhs.song.isExplicit == rhs.song.isExplicit
            && lhs.index == rhs.index
            && lhs.showAlbum == rhs.showAlbum
            && lhs.showsArtist == rhs.showsArtist
            && lhs.isCurrentOverride == rhs.isCurrentOverride
            && lhs.isSelected == rhs.isSelected
            && lhs.selectionVersion == rhs.selectionVersion
            && lhs.playlist?.id == rhs.playlist?.id
            && lhs.playlistIndex == rhs.playlistIndex
            && lhs.listVersion == rhs.listVersion
            && lhs.enableBuiltInDrag == rhs.enableBuiltInDrag
    }
}

private struct ConditionalTrackDraggable: ViewModifier {
    let isEnabled: Bool
    let label: () -> String
    let payload: () -> TrackDragPayload

    func body(content: Content) -> some View {
        if isEnabled {
            content.trackDraggable(label: label, payload: payload)
        } else {
            content
        }
    }
}

struct SongRowSelection {
    var ids: Set<String> = []
    var anchor: String?
    private(set) var version: Int = 0

    mutating func toggle(_ rowID: String, orderedRowIDs: [String]) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        toggle(rowID, orderedRowIDs: orderedRowIDs, modifiers: flags)
    }

    mutating func toggle(
        _ rowID: String,
        orderedRowIDs: [String],
        modifiers flags: NSEvent.ModifierFlags
    ) {
        if flags.contains(.shift),
           let anchorID = anchor ?? ids.first,
           let anchorIdx = orderedRowIDs.firstIndex(of: anchorID),
           let targetIdx = orderedRowIDs.firstIndex(of: rowID) {
            let range = min(anchorIdx, targetIdx)...max(anchorIdx, targetIdx)
            if flags.contains(.command) {
                ids.formUnion(orderedRowIDs[range])
            } else {
                ids = Set(orderedRowIDs[range])
            }
        } else if flags.contains(.command) {
            if ids.contains(rowID) {
                ids.remove(rowID)
                if ids.isEmpty { anchor = nil }
            } else {
                ids.insert(rowID)
                anchor = rowID
            }
        } else {
            ids = ids == [rowID] ? [] : [rowID]
            anchor = ids.isEmpty ? nil : rowID
        }
        version &+= 1
    }

    mutating func toggle(_ id: SubsonicSong.ID, allSongs: [SubsonicSong]) {
        toggle(id, orderedRowIDs: allSongs.map(\.id))
    }

    func isSelected(_ rowID: String) -> Bool { ids.contains(rowID) }

    func selectedSongs(from allSongs: [SubsonicSong]) -> [SubsonicSong] {
        allSongs.filter { ids.contains($0.id) }
    }

    func selectedItems<T: Identifiable>(from items: [T]) -> [T] where T.ID == String {
        items.filter { ids.contains($0.id) }
    }

    mutating func prune(validRowIDs: Set<String>) {
        let pruned = ids.intersection(validRowIDs)
        let prunedAnchor = anchor.flatMap { validRowIDs.contains($0) ? $0 : nil }
        guard pruned != ids || prunedAnchor != anchor else { return }
        ids = pruned
        anchor = prunedAnchor
        version &+= 1
    }

    mutating func clear() {
        guard !ids.isEmpty || anchor != nil else { return }
        ids.removeAll()
        anchor = nil
        version &+= 1
    }
}
