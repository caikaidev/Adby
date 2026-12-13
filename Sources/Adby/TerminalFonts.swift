#if os(macOS)
import AppKit
import CoreText
import AdbyCore

enum TerminalFontChoice: String, CaseIterable {
    case jetBrainsMono
    case hack
    case system
    case automatic

    var displayName: String {
        switch self {
        case .jetBrainsMono: return "JetBrains Mono"
        case .hack: return "Hack"
        case .system: return L("System Monospaced")
        case .automatic: return L("Automatic (Installed Nerd Font)")
        }
    }

    var postScriptName: String? {
        switch self {
        case .jetBrainsMono: return "JetBrainsMono-Regular"
        case .hack: return "Hack-Regular"
        case .system, .automatic: return nil
        }
    }
}

enum TerminalFonts {
    static var resourceBundle: Bundle {
        // Packaged apps keep SwiftPM bundles in Contents/Resources.
        if let url = Bundle.main.url(forResource: "Adby_Adby", withExtension: "bundle"),
           let bundle = Bundle(url: url) { return bundle }
        return Bundle.module
    }

    static let families = ["JetBrainsMono", "Hack"]
    static let styles = ["Regular", "Bold", "Italic", "BoldItalic"]

    static func url(family: String, style: String) -> URL? {
        resourceBundle.url(forResource: "\(family)-\(style)", withExtension: "ttf",
                           subdirectory: "Fonts/\(family)")
    }

    // Register once, only in this process. No installation in the user's font library.
    private static let registration: Void = {
        for family in families {
            for style in styles {
                guard let url = url(family: family, style: style) else {
                    DiagnosticLog.shared.error("terminal", "Missing bundled font: \(family)-\(style)")
                    continue
                }
                var error: Unmanaged<CFError>?
                if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error),
                   let error = error?.takeRetainedValue(),
                   CFErrorGetCode(error) != CTFontManagerError.alreadyRegistered.rawValue {
                    DiagnosticLog.shared.error("terminal", "Could not register \(family)-\(style): \(error)")
                }
            }
        }
    }()

    static func register() { _ = registration }
}
#endif
