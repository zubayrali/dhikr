import SwiftUI
import AppKit

enum DS {
    enum Colors {
        static let accent = DSColor.dynamic(
            light: DSColor.rgb(0x24744A),
            dark: DSColor.rgb(0x78C79B)
        )
        static let accentStrong = DSColor.dynamic(
            light: DSColor.rgb(0x175538),
            dark: DSColor.rgb(0xA3E1BE)
        )
        static let accentSurface = DSColor.dynamic(
            light: DSColor.rgb(0xE3F0E8),
            dark: DSColor.rgb(0x22362B)
        )
        static let accentSurfaceStrong = DSColor.dynamic(
            light: DSColor.rgb(0xCFE5D8),
            dark: DSColor.rgb(0x2B4638)
        )
        static let accentForeground = DSColor.dynamic(
            light: DSColor.rgb(0xFFFFFF),
            dark: DSColor.rgb(0x10251A)
        )

        static let popoverBackdrop = DSColor.dynamic(
            light: DSColor.rgb(0xFFFFFF, alpha: 0.68),
            dark: DSColor.rgb(0x000000, alpha: 0.42)
        )
        static let chartTrack = DSColor.dynamic(
            light: DSColor.rgb(0x000000, alpha: 0.07),
            dark: DSColor.rgb(0xFFFFFF, alpha: 0.10)
        )
        static let popoverCardFill = DSColor.dynamic(
            light: DSColor.rgb(0xFFFFFF, alpha: 0.38),
            dark: DSColor.rgb(0xFFFFFF, alpha: 0.075)
        )
        static let popoverControlFill = DSColor.dynamic(
            light: DSColor.rgb(0x000000, alpha: 0.055),
            dark: DSColor.rgb(0xFFFFFF, alpha: 0.085)
        )
        static var popoverHairline: Color {
            if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                return DSColor.dynamic(
                    light: DSColor.rgb(0x000000, alpha: 0.24),
                    dark: DSColor.rgb(0xFFFFFF, alpha: 0.28)
                )
            }
            return DSColor.dynamic(
                light: DSColor.rgb(0x000000, alpha: 0.09),
                dark: DSColor.rgb(0xFFFFFF, alpha: 0.11)
            )
        }
        static var hairline: Color {
            if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                return DSColor.dynamic(
                    light: DSColor.rgb(0x000000, alpha: 0.30),
                    dark: DSColor.rgb(0xFFFFFF, alpha: 0.35)
                )
            }
            return DSColor.dynamic(
                light: DSColor.rgb(0x000000, alpha: 0.10),
                dark: DSColor.rgb(0xFFFFFF, alpha: 0.12)
            )
        }

        static let primaryText = Color(nsColor: .labelColor)
        static let secondaryText = Color(nsColor: .secondaryLabelColor)
        static let tertiaryText = Color(nsColor: .tertiaryLabelColor)
        static let quaternaryText = Color(nsColor: .quaternaryLabelColor)

        static let warning = DSColor.dynamic(
            light: DSColor.rgb(0x9A5B00),
            dark: DSColor.rgb(0xF0B45C)
        )
        static let error = DSColor.dynamic(
            light: DSColor.rgb(0xA93226),
            dark: DSColor.rgb(0xF28B82)
        )
    }

    enum Typography {
        static let count = Font.system(size: 34, weight: .bold, design: .rounded)
        static let headline = Font.headline
        static let body = Font.body
        static let bodyEmphasis = Font.body.weight(.medium)
        static let callout = Font.callout
        static let subheadline = Font.subheadline
        static let footnote = Font.footnote
        static let caption = Font.caption
        static let captionEmphasis = Font.caption.weight(.semibold)

        static let arabicDisplay = Font.custom("GeezaPro", size: 28)
        static let arabicTitle = Font.custom("GeezaPro", size: 22)
        static let arabicBody = Font.custom("GeezaPro", size: 15)
        static let arabicCaption = Font.custom("GeezaPro", size: 12)
    }

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let small: CGFloat = 6
        static let medium: CGFloat = 10
        static let large: CGFloat = 14
        static let extraLarge: CGFloat = 20
        static let capsule: CGFloat = 999
    }

    enum Layout {
        static let hairline: CGFloat = 0.5
        static let panelWidth: CGFloat = 332
        static let settingsRowMinHeight: CGFloat = 34
        static let settingsRowIconSize: CGFloat = 26
        static let settingsRowTextInset: CGFloat = settingsRowIconSize + Spacing.md
    }
}

private enum DSColor {
    static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        let color = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
        return Color(nsColor: color)
    }
}
