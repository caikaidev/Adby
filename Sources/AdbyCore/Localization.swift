import Foundation

/// UI language. `system` follows the macOS language order.
public enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    /// Names are shown in their own language so a user can always find theirs.
    public var displayName: String {
        switch self {
        case .system: return L("System Language")
        case .english: return "English"
        case .simplifiedChinese: return "简体中文" // l10n-ignore
        }
    }

    public var locale: Locale { Locale(identifier: self == .system ? "en" : rawValue) }

    /// Maps a preference to a concrete language using the system's preferred
    /// language list (most preferred first).
    public static func resolve(_ preference: AppLanguage, preferredLanguages: [String]) -> AppLanguage {
        if preference != .system { return preference }
        for code in preferredLanguages {
            let lower = code.lowercased()
            if lower.hasPrefix("zh") { return .simplifiedChinese }
            if lower.hasPrefix("en") { return .english }
        }
        return .english
    }
}

/// String lookup for the app's own language setting. Keys are the English
/// source strings; other languages come from `<code>.lproj/Localizable.strings`
/// in this module. A bare SwiftPM executable has no main bundle localizations,
/// so the language is resolved here rather than by `Bundle.main`.
public final class Localization: @unchecked Sendable {
    public static let shared = Localization()
    public static let preferenceKey = "adby.language"

    private let lock = NSLock()
    private var table: [String: String] = [:]
    private var _language: AppLanguage = .english

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.preferenceKey) ?? ""
        apply(AppLanguage(rawValue: raw) ?? .system)
    }

    public var preference: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: Self.preferenceKey) ?? "") ?? .system
    }

    /// The concrete language in use, never `.system`.
    public var language: AppLanguage {
        lock.lock(); defer { lock.unlock() }
        return _language
    }

    public var locale: Locale { language.locale }

    /// Persists the preference and switches the table.
    public func setPreference(_ preference: AppLanguage) {
        UserDefaults.standard.set(preference.rawValue, forKey: Self.preferenceKey)
        apply(preference)
    }

    /// Re-resolves `.system` after the macOS language list changed.
    public func reloadSystemLanguage() { apply(preference) }

    /// For tests: switches the language without touching user defaults.
    public func use(_ language: AppLanguage) { apply(language) }

    private func apply(_ preference: AppLanguage) {
        let resolved = AppLanguage.resolve(preference, preferredLanguages: Locale.preferredLanguages)
        let strings = Self.loadTable(resolved)
        lock.lock()
        _language = resolved
        table = strings
        lock.unlock()
    }

    public static func loadTable(_ language: AppLanguage) -> [String: String] {
        guard language != .english, language != .system,
              let url = resourceBundle.url(forResource: "Localizable", withExtension: "strings",
                                          subdirectory: nil, localization: language.rawValue),
              let dict = NSDictionary(contentsOf: url) as? [String: String] else { return [:] }
        return dict
    }

    private static var resourceBundle: Bundle {
        if let url = Bundle.main.url(forResource: "Adby_AdbyCore", withExtension: "bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }

    public func string(_ key: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return table[key] ?? key
    }
}

/// Localized string for an English key. Arguments fill `%@` (or positional
/// `%1$@`) placeholders and are formatted with `String(describing:)`, so every
/// placeholder is `%@` whatever the argument type.
public func L(_ key: String, _ args: Any...) -> String {
    let format = Localization.shared.string(key)
    guard !args.isEmpty else { return format }
    return String(format: format, arguments: args.map { String(describing: $0) as NSString })
}
