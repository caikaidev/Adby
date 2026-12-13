import Foundation

/// Finds the `applicationId` of an Android project's app module from its Gradle
/// scripts, so a project without `.adby.json` still selects its own app.
/// Only literal values are recognized; ids computed in code or from the version
/// catalog yield nil.
public enum ApplicationIdDetector {
    private static let pattern = try! NSRegularExpression(
        pattern: #"^[ \t]*applicationId(?:[ \t]*=[ \t]*|[ \t]+)["']([A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+)["']"#,
        options: [.anchorsMatchLines])

    public static func parse(_ script: String) -> String? {
        let range = NSRange(script.startIndex..., in: script)
        guard let match = pattern.firstMatch(in: script, range: range),
              let id = Range(match.range(at: 1), in: script) else { return nil }
        return String(script[id])
    }

    /// Looks in `app/` first, then in the other top-level module folders.
    public static func detect(projectRoot: String) -> String? {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: projectRoot, isDirectory: true)
        let others = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { $0 != "app" && !$0.hasPrefix(".") && $0 != "build" && $0 != "gradle" }
            .sorted()
        for module in ["app"] + others {
            for name in ["build.gradle.kts", "build.gradle"] {
                let file = root.appendingPathComponent(module).appendingPathComponent(name)
                if let text = try? String(contentsOf: file, encoding: .utf8), let id = parse(text) { return id }
            }
        }
        return nil
    }
}
