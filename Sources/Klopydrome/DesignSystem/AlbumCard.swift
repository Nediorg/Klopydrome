import NavidromeClient
import SwiftUI

struct AlbumCard: View {
    let album: SubsonicAlbum
    var width: CGFloat = 165
    var showsArtist: Bool = true
    var showsYear: Bool = false
    var reservesTitleLines: Bool = true

    @Environment(AppState.self) private var app
    @State private var hovering = false

    private var isStarred: Bool { app.isStarred(album) }

    var body: some View {
        MediaCard(
            width: width,
            title: album.displayName,
            subtitle: showsArtist ? album.artist : nil,
            line2: (showsYear && album.year != nil) ? String(album.year!) : nil,
            reservesTitleLines: reservesTitleLines
        ) {
            CoverArtView(coverArt: album.coverArt, size: width, cornerRadius: 6, shadow: true)
        } trailingBadge: {
            MediaCardFavoriteBadge(
                isStarred: isStarred,
                visible: hovering || isStarred,
                accessibilityLabel: isStarred
                    ? "Remove album from Favorites".localized
                    : "Add Album to Favorites".localized
            ) {
                app.toggleStar(album)
            }
        }
        .scrollGatedHover($hovering)
        .draggable(TrackDragPayload.album(album.id))
        .accessibilityLabel(album.displayName)
        .accessibilityAction(named: isStarred ? "Remove from Favorites".localized : "Add to Favorites".localized) {
            app.toggleStar(album)
        }
        .contextMenu {
            AlbumContextMenuItems(album: album)
        }
    }
}

extension AlbumCard: Equatable {
    static func == (lhs: AlbumCard, rhs: AlbumCard) -> Bool {
        lhs.album.id == rhs.album.id
            && lhs.album.title == rhs.album.title
            && lhs.album.name == rhs.album.name
            && lhs.album.artist == rhs.album.artist
            && lhs.album.year == rhs.album.year
            && lhs.album.coverArt == rhs.album.coverArt
            && lhs.album.starred == rhs.album.starred
            && lhs.width == rhs.width
            && lhs.showsArtist == rhs.showsArtist
            && lhs.showsYear == rhs.showsYear
            && lhs.reservesTitleLines == rhs.reservesTitleLines
    }
}
