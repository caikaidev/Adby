import Foundation

/// Argument templates, never a shell command. VS Code: ["--goto", "{path}:{line}"];
/// Android Studio/IntelliJ launcher: ["--line", "{line}", "{path}"].
public struct SourceEditor: Codable, Equatable {
    public var executable: String
    public var arguments: [String]
    public init(executable: String, arguments: [String]) {
        self.executable = executable; self.arguments = arguments
    }
    public func expandedArguments(path: String, line: Int) -> [String] {
        arguments.map {
            // Replace line first so a literal {line} in a filename stays intact.
            $0.replacingOccurrences(of: "{line}", with: String(max(1, line)))
                .replacingOccurrences(of: "{path}", with: path)
        }
    }
}
