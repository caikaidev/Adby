#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Observable wrapper around `Localization.shared`. Views apply
/// `.id(language.language)` to their content so every string is rebuilt when
/// the language changes, while view-owned state objects survive.
@MainActor
final class LanguageSettings: ObservableObject {
    @Published private(set) var preference = Localization.shared.preference
    @Published private(set) var language = Localization.shared.language
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemLanguageChanged() }
        }
    }

    func select(_ preference: AppLanguage) {
        guard preference != self.preference else { return }
        Localization.shared.setPreference(preference)
        self.preference = preference
        update()
    }

    private func systemLanguageChanged() {
        guard preference == .system else { return }
        Localization.shared.reloadSystemLanguage()
        update()
    }

    private func update() {
        let resolved = Localization.shared.language
        guard resolved != language else { return }
        DiagnosticLog.shared.info("app", "UI language: \(preference.rawValue) → \(resolved.rawValue)")
        language = resolved
    }
}

/// Menu picker used in the status bar and the app menu.
struct LanguagePicker: View {
    @ObservedObject var settings: LanguageSettings

    var body: some View {
        Picker(L("Language"), selection: Binding(get: { settings.preference }, set: { settings.select($0) })) {
            ForEach(AppLanguage.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        // Menu items in the app menu are otherwise kept with their old titles.
        .id(settings.language)
    }
}
#endif
