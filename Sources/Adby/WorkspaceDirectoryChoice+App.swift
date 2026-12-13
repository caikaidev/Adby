#if os(macOS)
import AdbyCore

extension WorkspaceDirectoryChoice {
    /// Short menu label; `path` stays the full, unambiguous value.
    var title: String {
        switch origin {
        case .project:
            return L("Project · %@", lastPathComponent)
        case .terminal:
            return L("Worktree %@ · %@", tabNumber ?? 0, lastPathComponent)
        case .agent:
            return L("Agent session · %@", lastPathComponent)
        case .remembered:
            return L("Fix checkout · %@", lastPathComponent)
        }
    }
}
#endif
