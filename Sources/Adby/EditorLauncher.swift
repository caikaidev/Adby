#if os(macOS)
import AppKit
import AdbyCore

/// Hands a folder to Visual Studio Code through Launch Services. The `code`
/// shell command is not used: a Finder-launched app does not inherit the user's
/// shell PATH, and VS Code (or Insiders) may live outside /Applications.
@MainActor
enum EditorLauncher {
    private static let bundleIdentifiers = ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]
    /// A hit is cached for the session; a miss is retried so installing VS Code
    /// while Adby runs does not need a restart.
    private static let missLifetime: TimeInterval = 30
    private static var resolved: (url: URL?, icon: NSImage?, at: Date)?

    private static func resolve() -> (url: URL?, icon: NSImage?) {
        let now = Date()
        if let resolved, resolved.url != nil || now.timeIntervalSince(resolved.at) < missLifetime {
            return (resolved.url, resolved.icon)
        }
        let workspace = NSWorkspace.shared
        var found: URL?
        for identifier in bundleIdentifiers {
            if let url = workspace.urlForApplication(withBundleIdentifier: identifier) {
                found = url
                break
            }
        }
        let value = (found, found.map { workspace.icon(forFile: $0.path) })
        resolved = (value.0, value.1, now)
        return value
    }

    static var vscodeURL: URL? { resolve().url }
    static var vscodeIcon: NSImage? { resolve().icon }
    static var canOpenInVSCode: Bool { resolve().url != nil }

    @discardableResult
    static func openInVSCode(_ directory: String) -> Bool {
        let path = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, let app = vscodeURL else { return false }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = true
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: configuration) { _, error in
            guard let error else { return }
            DiagnosticLog.shared.warning("editor", "VS Code could not open \(folder.path): \(error.localizedDescription)")
        }
        return true
    }
}
#endif
