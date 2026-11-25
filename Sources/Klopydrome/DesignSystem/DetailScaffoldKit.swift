import NavidromeClient
import SwiftUI

struct DetailUnavailableView: View {
    var title: String = "Failed to load tracks".localized
    let message: String
    var systemImage: String = "exclamationmark.triangle"
    var padded: Bool = true
    var onRetry: (() -> Void)?

    var body: some View {
        let content = ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            if let onRetry {
                Button("Retry".localized, action: onRetry)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            }
        }
        if padded {
            content
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                .padding(.bottom, 60)
        } else {
            content
        }
    }
}

struct LibraryUnavailableView: View {
    let title: String
    let systemImage: String
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        DetailUnavailableView(
            title: title,
            message: message,
            systemImage: systemImage,
            padded: false,
            onRetry: retry
        )
    }
}

enum LastFMText {
    static func clean(_ raw: String, lastFmUrl: String?) -> String {
        var text = raw
        if let lastFm = lastFmUrl, !lastFm.isEmpty {
            text = text.replacingOccurrences(
                of: "<a href=\"[^\"]+\">Read more on Last.fm</a>",
                with: "[Read more on Last.fm](\(lastFm))",
                options: .regularExpression
            )
            if !text.contains("[Read more on Last.fm]") {
                text = text.replacingOccurrences(
                    of: "Read more on Last.fm",
                    with: "[Read more on Last.fm](\(lastFm))"
                )
            }
        }
        return text
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleanOrNil(_ raw: String, lastFmUrl: String?) -> String? {
        let cleaned = clean(raw, lastFmUrl: lastFmUrl)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func markdownText(_ cleaned: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: cleaned,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(verbatim: cleaned)
    }
}

struct InfoMetaRow: View {
    let label: String
    let value: String?
    var spacing: CGFloat = 10

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 140, alignment: .trailing)
            Text(value ?? "—")
                .font(.callout)
                .foregroundStyle(value == nil ? .tertiary : .primary)
                .textSelection(.enabled)
            Spacer()
        }
    }
}

struct InfoSheetFooter: View {
    let onClose: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button("Done".localized, action: onClose)
                .keyboardShortcut(.defaultAction)
        }
    }
}

struct DetailInlineErrorBanner: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Button("Retry".localized) {
                onRetry()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AMColor.surfaceLight.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AMColor.divider, lineWidth: 1)
        )
    }
}
