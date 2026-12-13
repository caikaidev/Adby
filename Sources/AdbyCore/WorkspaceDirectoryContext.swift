import Foundation

/// One terminal tab's working directory, sampled when an operation asks which
/// workspace it should target.
public struct WorkspaceTerminalDirectory: Equatable, Sendable {
    public let number: Int
    public let path: String

    public init(number: Int, path: String) {
        self.number = number
        self.path = path
    }
}

/// A directory an operation (image import, agent send) can use explicitly
/// without changing the project selected in the toolbar.
public struct WorkspaceDirectoryChoice: Identifiable, Hashable, Sendable {
    public enum Origin: String, Hashable, Sendable {
        case project
        case terminal
        case agent
        /// The checkout this design review was last fixed in; remembered so
        /// follow-up sends default to the same worktree.
        case remembered
    }

    public let path: String
    public let origin: Origin
    /// Terminal tab number for `.terminal`; nil for every other origin.
    public let tabNumber: Int?

    public init(path: String, origin: Origin, tabNumber: Int? = nil) {
        self.path = path
        self.origin = origin
        self.tabNumber = tabNumber
    }

    public var id: String {
        switch origin {
        case .project: return "project:\(path)"
        case .terminal: return "terminal:\(tabNumber ?? 0):\(path)"
        case .agent: return "agent:\(path)"
        case .remembered: return "remembered:\(path)"
        }
    }

    public var lastPathComponent: String { URL(fileURLWithPath: path).lastPathComponent }
}

/// Candidate directories plus the one an operation should preselect.
public struct WorkspaceDirectoryContext: Equatable, Sendable {
    public let projectPath: String
    public let choices: [WorkspaceDirectoryChoice]
    public let defaultChoiceID: String?

    public init(projectPath: String, choices: [WorkspaceDirectoryChoice], defaultChoiceID: String?) {
        self.projectPath = projectPath
        self.choices = choices
        self.defaultChoiceID = defaultChoiceID
    }

    public var isAmbiguous: Bool { choices.count > 1 }

    public var defaultChoice: WorkspaceDirectoryChoice? {
        choices.first { $0.id == defaultChoiceID } ?? choices.first
    }

    public func choice(for path: String) -> WorkspaceDirectoryChoice? {
        let target = WorkspaceDirectoryResolver.canonical(path)
        guard let target else { return nil }
        return choices.first { WorkspaceDirectoryResolver.contains($0.path, target) }
    }
}

/// Resolves the single-directory case without prompting and keeps genuinely
/// different repositories separate. Paths inside the project collapse to the
/// project root, so `cd app/src` does not look like another workspace.
///
/// The preselected choice follows the fix workflow: the checkout the current
/// review was last fixed in, then the active terminal's checkout, then the
/// project. The agent's own session directories are offered as choices but no
/// longer steer the default, because with one conversation per checkout the
/// default should follow where the user works, not where a session happens to
/// be.
public enum WorkspaceDirectoryResolver {
    public static func context(
        projectPath: String,
        terminals: [WorkspaceTerminalDirectory],
        agentSessionPaths: [String] = [],
        preferredPath: String? = nil,
        rememberedPath: String? = nil
    ) -> WorkspaceDirectoryContext {
        let project = canonical(projectPath)
        var choices: [WorkspaceDirectoryChoice] = []
        if let project {
            choices.append(WorkspaceDirectoryChoice(path: project, origin: .project))
        }

        var external: [WorkspaceDirectoryChoice] = []
        for terminal in terminals {
            guard let path = canonical(terminal.path) else { continue }
            if let projectRoot = project, WorkspaceDirectoryResolver.contains(projectRoot, path) { continue }
            add(WorkspaceDirectoryChoice(path: path, origin: .terminal, tabNumber: terminal.number), to: &external)
        }
        for agent in agentSessionPaths {
            guard let path = canonical(agent),
                  !(project.map { WorkspaceDirectoryResolver.contains($0, path) } ?? false) else { continue }
            add(WorkspaceDirectoryChoice(path: path, origin: .agent), to: &external)
        }
        if let remembered = rememberedPath.flatMap(canonical),
           !(project.map { WorkspaceDirectoryResolver.contains($0, remembered) } ?? false) {
            add(WorkspaceDirectoryChoice(path: remembered, origin: .remembered), to: &external)
        }
        choices.append(contentsOf: external)

        let rememberedChoice = rememberedPath.flatMap(canonical).flatMap { path in
            choices.first { WorkspaceDirectoryResolver.contains($0.path, path) }
        }
        let preferredChoice = preferredPath.flatMap(canonical).flatMap { path in
            choices.first { WorkspaceDirectoryResolver.contains($0.path, path) }
        }
        let projectChoice = canonical(projectPath).flatMap { path in
            choices.first { $0.path == path && $0.origin == .project }
        }
        return WorkspaceDirectoryContext(
            projectPath: canonical(projectPath) ?? projectPath,
            choices: choices,
            defaultChoiceID: (rememberedChoice ?? preferredChoice ?? projectChoice ?? choices.first)?.id
        )
    }

    /// Absolute, symlink-resolved path used for comparison and display.
    public static func canonical(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url = URL(fileURLWithPath: trimmed).standardizedFileURL.resolvingSymlinksInPath()
        return url.path == "/" ? nil : url.path
    }

    /// True when `path` is `root` or below it.
    public static func contains(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    private static func add(_ candidate: WorkspaceDirectoryChoice, to choices: inout [WorkspaceDirectoryChoice]) {
        guard !choices.contains(where: { WorkspaceDirectoryResolver.contains($0.path, candidate.path) }) else { return }
        choices.removeAll { WorkspaceDirectoryResolver.contains(candidate.path, $0.path) }
        choices.append(candidate)
    }
}

/// Walks up from a terminal directory to the nearest directory that looks like
/// a Gradle project root. Used only when scanning for Android modules; the
/// selected project root itself is never rewritten.
public enum AndroidProjectRootLocator {
    public static let markers = ["settings.gradle", "settings.gradle.kts", "gradlew", ".adby.json"]

    public static func nearest(from path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return path }
        let start = URL(fileURLWithPath: trimmed).standardizedFileURL
        var current = start
        while current.path != "/" {
            if markers.contains(where: { FileManager.default.fileExists(atPath: current.appendingPathComponent($0).path) }) {
                return current.path
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return start.path
    }
}
