import Foundation

/// Source search follows the checkout the user is looking at. The primary
/// checkout keeps the project folder plus the configured extra roots; a linked
/// worktree is searched on its own so its branch content, not the main
/// checkout's, is what the results come from.
public enum CheckoutSearchRoots {
    public static func roots(checkout: String?, isPrimary: Bool,
                             projectRoot: String, config: ProjectConfig) -> [String] {
        let raw = isPrimary ? projectRoot : (checkout ?? "")
        guard let base = GitWorktrees.canonical(raw), !base.isEmpty else { return [] }
        var roots = [base]
        for root in config.resolvedSourceRoots(projectRoot: base) where !roots.contains(root) {
            roots.append(root)
        }
        return roots
    }
}
