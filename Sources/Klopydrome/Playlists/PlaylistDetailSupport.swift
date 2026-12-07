import NavidromeClient
import SwiftUI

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

struct PlaylistScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 36
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

@MainActor
@Observable
final class PlaylistScrollState {
    var isScrolled = false
}

struct PlaylistTopBar: View {
    let scrollState: PlaylistScrollState
    let detail: (title: String, isSyncing: Bool)
    let filter: (text: Binding<String>, counts: (filtered: Int, total: Int)?)
    let sort: (option: Binding<PlaylistTrackSort>, ascending: Binding<Bool>)

    var body: some View {
        let scrolled = scrollState.isScrolled
        LibraryHeader(
            title: detail.title,
            titleVisible: scrolled,
            searchText: filter.text,
            isLoading: scrolled && detail.isSyncing,
            filteredCount: filter.counts?.filtered,
            totalCount: filter.counts?.total
        ) {
            Picker("Sort".localized, selection: sort.option) {
                ForEach(PlaylistTrackSort.allCases) { option in
                    Text(option.label.localized).tag(option)
                }
            }
            .pickerStyle(.inline)

            Divider()

            Picker("Order".localized, selection: sort.ascending) {
                Text("Ascending".localized).tag(true)
                Text("Descending".localized).tag(false)
            }
            .pickerStyle(.inline)
        }
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                AMColor.background.opacity(0.80)
            }
        }
    }
}

struct PlaylistScrollHeaderObserver: ViewModifier {
    let scrollState: PlaylistScrollState

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top > 150
            } action: { _, scrolled in
                guard scrolled != scrollState.isScrolled else { return }
                scrollState.isScrolled = scrolled
            }
        } else {
            content
                .coordinateSpace(name: "playlistScrollSpace")
                .onPreferenceChange(PlaylistScrollOffsetKey.self) { minY in
                    let scrolled = minY < -114
                    guard scrolled != scrollState.isScrolled else { return }
                    scrollState.isScrolled = scrolled
                }
        }
    }
}
