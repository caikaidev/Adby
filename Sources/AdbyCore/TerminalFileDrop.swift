import Foundation

public enum TerminalFileDrop {
    /// Quote local paths as shell arguments, without sending terminal control input.
    public static func text(for urls: [URL]) -> String? {
        guard !urls.isEmpty, urls.allSatisfy({
            $0.isFileURL && !$0.path.isEmpty &&
                $0.path.rangeOfCharacter(from: .controlCharacters) == nil
        }) else { return nil }
        return urls.map {
            "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ") + " "
    }
}
