import AppKit
import NavidromeClient
import SwiftUI

enum AMColor {
    static let background = adaptive(light: 0xF5F5F7, dark: 0x1C1C1E)
    static let sidebarSelection = adaptive(light: 0xDCDCE2, dark: 0x3A3A3E)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x2C2C2E)
    static let surfaceLight = adaptive(light: 0xEBEBEF, dark: 0x3A3A3C)
    static let divider = adaptive(light: 0xE2E2E6, dark: 0x38383A, alpha: 0.4)
    static let accent = Color.accentColor
    static let secondaryNSColor = adaptiveNSColor(
        light: 0x6C6C70,
        dark: 0x98989D,
        highContrastLight: 0x48484A,
        highContrastDark: 0xC7C7CC
    )
    static let secondaryText = Color(nsColor: secondaryNSColor)
    static let primaryText = adaptive(light: 0x1C1C1E, dark: 0xF5F5F7)
    static let surfaceTertiaryHover = adaptive(light: 0xD1D1D6, dark: 0x48484A)
    static let playerBar = adaptive(light: 0xEFEFF1, dark: 0x161618)

    private static func adaptiveNSColor(
        light: UInt32,
        dark: UInt32,
        highContrastLight: UInt32? = nil,
        highContrastDark: UInt32? = nil
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastAqua,
                .darkAqua,
                .aqua
            ])
            switch match {
            case .accessibilityHighContrastDarkAqua:
                return NSColor(rgb: highContrastDark ?? dark)
            case .accessibilityHighContrastAqua:
                return NSColor(rgb: highContrastLight ?? light)
            case .darkAqua:
                return NSColor(rgb: dark)
            default:
                return NSColor(rgb: light)
            }
        }
    }

    private static func adaptive(
        light: UInt32,
        dark: UInt32,
        highContrastLight: UInt32? = nil,
        highContrastDark: UInt32? = nil
    ) -> Color {
        Color(nsColor: adaptiveNSColor(
            light: light,
            dark: dark,
            highContrastLight: highContrastLight,
            highContrastDark: highContrastDark
        ))
    }

    private static func adaptive(light: UInt32, dark: UInt32, alpha: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastAqua,
                .darkAqua,
                .aqua
            ])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let isHighContrast = match == .accessibilityHighContrastDarkAqua
                || match == .accessibilityHighContrastAqua
            let effectiveAlpha = isHighContrast ? min(1.0, alpha * 1.6) : alpha
            return (isDark ? NSColor(rgb: dark) : NSColor(rgb: light)).withAlphaComponent(effectiveAlpha)
        })
    }
}

enum AMFont {
    static let rowTitle = Font.callout.weight(.medium)
    static let rowSubtitle = Font.callout.weight(.regular)
    static let cardTitle = Font.callout.weight(.regular)
    static let cardSubtitle = Font.callout.weight(.regular)
    static let miniTitle = Font.system(size: 12, weight: .medium)
    static let miniSubtitle = Font.system(size: 12, weight: .regular)
    static let actionPill = Font.system(size: 14, weight: .semibold)
    static let actionPillIcon = Font.system(size: 13, weight: .semibold)
}

enum LayoutMetrics {
    static let playerBarMinWidth: CGFloat = 320
    static let playerBarMaxFraction: CGFloat = 0.32
    static let playerBarMaxWidth: CGFloat = 420
    static let sidebarIdealWidth: CGFloat = 220
    static let sidebarMaxWidth: CGFloat = 300
    static let detailColumnMinWidth: CGFloat = 750
    static let inspectorIdealWidth: CGFloat = 360
    static let windowMinWidth: CGFloat = 1000
}

private extension NSColor {
    convenience init(rgb hex: UInt32) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}