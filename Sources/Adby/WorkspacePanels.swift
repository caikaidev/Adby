#if os(macOS)
import Foundation

/// Panel visibility shared by the UI and the drive layer. The keys are the
/// previous `@AppStorage` keys, so existing installs keep their layout.
@MainActor
final class WorkspacePanels: ObservableObject {
    static let logcatVisibleKey = "adby.layout.logcatVisible"
    static let logcatDockKey = "adby.layout.logcatDock"

    @Published var logcatVisible: Bool {
        didSet { defaults.set(logcatVisible, forKey: Self.logcatVisibleKey) }
    }
    @Published var logcatDock: String {
        didSet { defaults.set(logcatDock, forKey: Self.logcatDockKey) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        logcatVisible = defaults.object(forKey: Self.logcatVisibleKey) as? Bool ?? true
        logcatDock = defaults.string(forKey: Self.logcatDockKey) ?? LogcatDock.bottom.rawValue
    }
}
#endif
