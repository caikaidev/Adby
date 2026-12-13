import Foundation

/// The folder handed to an external editor. The active checkout is the project
/// root of the current selection, or the linked worktree the terminal is bound
/// to, so opening the folder matches what the terminal and build scripts use.
public enum EditorTarget {
    public static func directory(activeCheckout: String?, projectRoot: String) -> String {
        let candidate = (activeCheckout ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = candidate.isEmpty ? projectRoot : candidate
        return GitWorktrees.canonical(raw) ?? raw
    }
}
