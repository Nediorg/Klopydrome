import Foundation

enum L10n {
    #if SWIFT_PACKAGE
    private static let bundle = Bundle.module
    #else
    private static let bundle = Bundle.main
    #endif

    static var preferredLanguageCode: String {
        bundle.preferredLocalizations.first?.lowercased() ?? "en"
    }

    static func text(_ key: String) -> String {
        NSLocalizedString(key, bundle: bundle, comment: "")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: .current, arguments: arguments)
    }
}

extension String {
    var localized: String { L10n.text(self) }
}

enum Pluralized {
    private static var isRussian: Bool {
        L10n.preferredLanguageCode.hasPrefix("ru")
    }

    static func song(_ count: Int) -> String {
        localizedNoun("plural.song", count: count)
    }

    static func album(_ count: Int) -> String {
        localizedNoun("plural.album", count: count)
    }

    static func star(_ count: Int) -> String {
        localizedNoun("plural.star", count: count)
    }

    static func track(_ count: Int) -> String {
        localizedNoun("plural.track", count: count)
    }

    private static func localizedNoun(_ key: String, count: Int) -> String {
        let form = isRussian ? russianForm(for: count) : (count == 1 ? "one" : "other")
        return L10n.text("\(key).\(form)")
    }

    private static func russianForm(for count: Int) -> String {
        let reducedCount = count % 100
        if reducedCount >= 11 && reducedCount <= 19 {
            return "many"
        }
        switch reducedCount % 10 {
        case 1: return "one"
        case 2, 3, 4: return "few"
        default: return "many"
        }
    }
}
