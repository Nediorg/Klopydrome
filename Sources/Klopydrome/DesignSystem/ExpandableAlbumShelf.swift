import NavidromeClient
import SwiftUI

struct ExpandableAlbumShelf<HeaderAccessory: View>: View {
    enum Style {
        case standard
        case compact

        var cardWidth: CGFloat { self == .compact ? 150 : 165 }
        var spacing: CGFloat { self == .compact ? 12 : 16 }
        var verticalPadding: CGFloat { self == .compact ? 8 : 4 }
        var horizontalPadding: CGFloat { self == .compact ? 4 : 0 }
    }

    @Environment(AppState.self) private var app
    @State private var isExpanded = false

    let albums: [SubsonicAlbum]
    var style: Style = .standard
    var titleFont: Font = .title2.bold()
    var showsYear: Bool = false
    var resetID: AnyHashable?
    @ViewBuilder var headerAccessory: () -> HeaderAccessory

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if isExpanded {
                grid
                    .transition(.opacity)
            } else {
                HorizontalShelf(spacing: style.spacing) {
                    ForEach(albums) { album in
                        albumButton(album)
                    }
                }
                .padding(.vertical, style.verticalPadding)
                .padding(.horizontal, style.horizontalPadding)
                .transition(.opacity)
            }
        }
        .animation(Motion.spring(Motion.expand), value: isExpanded)
        .onChange(of: resetID) { _, _ in
            isExpanded = false
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text("Albums".localized)
                        .font(titleFont)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse Albums".localized : "Show albums in grid".localized)
            Spacer()
            headerAccessory()
        }
    }

    private var grid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: style.cardWidth), spacing: style.spacing)],
            spacing: style.spacing
        ) {
            ForEach(albums) { album in
                albumButton(album)
            }
        }
        .padding(.vertical, style.verticalPadding)
        .padding(.horizontal, style.horizontalPadding)
    }

    private func albumButton(_ album: SubsonicAlbum) -> some View {
        Button {
            app.openAlbumInLibrary(album)
        } label: {
            AlbumCard(
                album: album,
                width: style.cardWidth,
                showsYear: showsYear,
                reservesTitleLines: true
            )
            .equatable()
        }
        .buttonStyle(.plain)
    }
}

extension ExpandableAlbumShelf where HeaderAccessory == EmptyView {
    init(
        albums: [SubsonicAlbum],
        style: Style = .standard,
        titleFont: Font = .title2.bold(),
        showsYear: Bool = false,
        resetID: AnyHashable? = nil
    ) {
        self.albums = albums
        self.style = style
        self.titleFont = titleFont
        self.showsYear = showsYear
        self.resetID = resetID
        self.headerAccessory = { EmptyView() }
    }
}
