import SwiftUI

struct MediaCard<Artwork: View, TrailingBadge: View>: View {
    var width: CGFloat = 165
    let title: String
    var subtitle: String?
    var line2: String?
    var reservesTitleLines: Bool = true
    @ViewBuilder let artwork: () -> Artwork
    @ViewBuilder var trailingBadge: () -> TrailingBadge

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 6) {
                artwork()
                    .frame(width: width, height: width)
                textBlock
            }
            .frame(width: width, alignment: .leading)
            .foregroundStyle(.primary)

            trailingBadge()
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var textBlock: some View {
        if reservesTitleLines {
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Title\nLine2")
                        .font(AMFont.cardTitle)
                        .lineLimit(2)
                    if subtitle?.isEmpty == false {
                        Text("Subtitle").font(AMFont.cardSubtitle)
                    }
                    if line2?.isEmpty == false {
                        Text("0000").font(AMFont.cardSubtitle)
                    }
                }
                .hidden()
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    titleLines
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                titleLines
            }
        }
    }

    @ViewBuilder
    private var titleLines: some View {
        Text(title)
            .font(AMFont.cardTitle)
            .lineLimit(reservesTitleLines ? 2 : 1)
        if let subtitle, !subtitle.isEmpty {
            Text(subtitle)
                .font(AMFont.cardSubtitle)
                .foregroundStyle(AMColor.secondaryText)
                .lineLimit(1)
        }
        if let line2, !line2.isEmpty {
            Text(line2)
                .font(AMFont.cardSubtitle)
                .foregroundStyle(AMColor.secondaryText)
                .lineLimit(1)
        }
    }
}

struct MediaCardFavoriteBadge: View {
    let isStarred: Bool
    let visible: Bool
    var accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        if visible {
            Button(action: action) {
                Image(systemName: isStarred ? "star.fill" : "star")
                    .font(.system(size: 13))
                    .foregroundStyle(isStarred ? AMColor.accent : .white)
                    .padding(5)
                    .background(Circle().fill(.black.opacity(0.35)))
            }
            .buttonStyle(.plain)
            .padding(6)
            .help(isStarred ? "Remove from Favorites".localized : "Add to Favorites".localized)
            .accessibilityLabel(accessibilityLabel)
            .transition(.opacity)
        }
    }
}
