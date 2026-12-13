#if os(macOS)
import AppKit
import SwiftUI

/// Claude Code-inspired palette. Claude orange is the accent; secondary text
/// uses the periwinkle from the same community palette; success, warning, error
/// and diff backgrounds follow the official dark/light tokens. Light mode keeps
/// the warm paper surface, dark mode uses the community `#1F1E1D` background.
/// Every color is a dynamic NSColor, so AppKit and SwiftUI both follow the
/// system appearance.
enum Theme {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            hex(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        }
    }

    static func hex(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// Freeze dynamic colors before handing them to RGB-only renderers or layers.
    /// The caller's drawing appearance can differ from the hosted view's.
    static func resolved(_ color: NSColor, for appearance: NSAppearance) -> NSColor {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }

    /// Applies the user's appearance preference ("system" / "light" / "dark")
    /// to the whole app. Called before the windows appear so AppKit views
    /// (terminal) resolve their colors against the right appearance.
    static func applyAppearance(_ value: String) {
        switch value {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    enum NS {
        /// Main window background. Dark is the community Claude background.
        static let canvas = dynamic(0xF5F4EF, 0x1F1E1D)
        /// Toolbar, panel header strips, status bar.
        static let panel = dynamic(0xECE8E0, 0x272421)
        /// Text areas: Logcat, terminal, task output. Dark matches the
        /// community Claude background exactly.
        static let surface = dynamic(0xFBFAF6, 0x1F1E1D)
        static let separator = dynamic(0xDED8CE, 0x3C3833)
        static let text = dynamic(0x1F1E1D, 0xF5F4EF)
        /// Periwinkle secondary from the Claude palette.
        static let secondaryText = dynamic(0x6E6A7F, 0xB1B9F9)
        static let accent = dynamic(0xD77757, 0xD77757)
        static let success = dynamic(0x2C7A39, 0x4EBA65)
        static let warning = dynamic(0xB7791F, 0xFFC107)
        static let danger = dynamic(0xAB2B3F, 0xFF6B80)
        static let selection = dynamic(0xD7E3F4, 0x264F78)
        static let diffAdded = dynamic(0x69DB7C, 0x225C2B)
        static let diffRemoved = dynamic(0xFFA8B4, 0x7A2936)

        static let logVerbose = dynamic(0x8A857D, 0x8A857D)
        static let logDebug = dynamic(0x265F9C, 0x8FB5FF)
        static let logInfo = dynamic(0x2C7A39, 0x4EBA65)
        static let logWarn = dynamic(0xA66A00, 0xFFC107)
        static let logError = dynamic(0xAB2B3F, 0xFF6B80)
        static let logFatal = dynamic(0x7A4FBF, 0xAF87FF)
        static let logMatch = dynamic(0xFFE6A0, 0x5E4A00)
    }

    static let canvas = Color(nsColor: NS.canvas)
    static let panel = Color(nsColor: NS.panel)
    static let surface = Color(nsColor: NS.surface)
    static let separator = Color(nsColor: NS.separator)
    static let text = Color(nsColor: NS.text)
    static let secondaryText = Color(nsColor: NS.secondaryText)
    static let accent = Color(nsColor: NS.accent)
    static let success = Color(nsColor: NS.success)
    static let warning = Color(nsColor: NS.warning)
    static let danger = Color(nsColor: NS.danger)
    static let selection = Color(nsColor: NS.selection)
    static let diffAdded = Color(nsColor: NS.diffAdded)
    static let diffRemoved = Color(nsColor: NS.diffRemoved)
    static let idle = Color(nsColor: NS.logVerbose)

    /// 16 ANSI colors for the terminal (normal 0–7, bright 8–15), aligned with
    /// the Claude palette: orange/red, green, amber, periwinkle, violet, teal.
    static func ansiPalette(dark: Bool) -> [UInt32] {
        dark ? [
            0x1F1E1D, 0xFF6B80, 0x4EBA65, 0xFFC107, 0x6C9BFF, 0xAF87FF, 0x56B6C2, 0xF5F4EF,
            0x5F5B55, 0xFF8A9D, 0x78D98C, 0xFFD75E, 0x8FB5FF, 0xC7A9FF, 0x7FDDE5, 0xFFFFFF,
        ] : [
            0x1F1E1D, 0xAB2B3F, 0x2C7A39, 0xA66A00, 0x265F9C, 0x7A4FBF, 0x1F7A7A, 0x6E6A62,
            0x4F4B46, 0xC84A5A, 0x3E9A4D, 0xB7791F, 0x3B76B8, 0x9463D1, 0x2A8F8F, 0x1F1E1D,
        ]
    }
}
#endif
