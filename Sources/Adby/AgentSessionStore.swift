#if os(macOS)
import AppKit
import Combine
import SwiftUI
import AdbyCore

/// One agent conversation per checkout. The primary checkout keeps the shared
/// `ACPConnectionModel`; every linked worktree gets its own model — and its own
/// agent process — whose session directory is the worktree, so fixes and
/// /tap-check runs in different worktrees never share or steal one conversation.
///
/// The primary entry is registered at launch (without connecting; the agent
/// process still only starts when the agent window or a review send needs it).
/// Worktree entries are created on explicit intent: confirming a review send
/// that targets the worktree, or opening a session from the tab strip's menu.
@MainActor
final class AgentSessionStore: ObservableObject {
    struct Entry: Identifiable {
        /// Canonical checkout path; the entry's model runs its session there.
        let checkoutPath: String
        let model: ACPConnectionModel
        let isPrimary: Bool
        var id: String { checkoutPath }

        var displayName: String {
            URL(fileURLWithPath: checkoutPath).lastPathComponent
        }
    }

    static let defaultMaximumSessions = 4
    static let maximumSessionsRange = 1...4
    static let maximumSessionsKey = "adby.agent.maximumSessions"

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var selectedID: String?
    @Published var maximumSessions: Int {
        didSet {
            let clamped = min(Self.maximumSessionsRange.upperBound,
                               max(Self.maximumSessionsRange.lowerBound, maximumSessions))
            if clamped != maximumSessions {
                maximumSessions = clamped
                return
            }
            defaults.set(clamped, forKey: Self.maximumSessionsKey)
        }
    }

    /// Fired after any entry's prompt settles, carrying the conversation and
    /// its checkout. The review loop uses it to advance a staged run bound
    /// to that checkout; the checkout is nil for a primary model that has
    /// no entry registered yet.
    var onPromptCompleted: ((ACPConnectionModel, String?) -> Void)?

    /// How a new worktree session starts. Production attaches the model to
    /// the checkout (spawning its agent process); tests install a recorder.
    var startSessionHandler: (ACPConnectionModel, String) -> Void = { model, path in
        model.attach(projectPath: path)
    }

    /// The shared conversation for the primary checkout. Bound from the main
    /// window's `onAppear` (same pattern as `ReviewAgentLoopCoordinator`),
    /// because creating it in the `App` init would front-load AppKit side
    /// effects ahead of application launch.
    private(set) var primary: ACPConnectionModel?
    private let defaults: UserDefaults
    /// Keyed by model identity, so renaming the primary's checkout keeps its
    /// subscriptions attached.
    private var observations: [ObjectIdentifier: AnyCancellable] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.maximumSessionsKey) as? Int ?? Self.defaultMaximumSessions
        maximumSessions = min(Self.maximumSessionsRange.upperBound,
                              max(Self.maximumSessionsRange.lowerBound, stored))
    }

    /// Idempotent wiring from the main window; re-appearing windows and new
    /// WindowGroup instances call it again without duplicating subscriptions.
    var workspaceEnvironment: ((String) -> [String: String])?

    func bind(primary: ACPConnectionModel) {
        guard self.primary == nil else { return }
        primary.workspaceEnvironment = workspaceEnvironment
        self.primary = primary
        observe(primary)
    }

    var canAdd: Bool { entries.count < maximumSessions }

    var selectedModel: ACPConnectionModel? {
        entries.first { $0.id == selectedID }?.model ?? primary
    }

    // MARK: - Lookup and creation

    /// Canonical checkout path: symlink-resolved, trailing slashes dropped.
    /// Shared with the review loop, which routes completions by checkout.
    static func canonical(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let resolved = GitWorktrees.canonical(trimmed) ?? (trimmed.isEmpty ? nil : trimmed) else { return nil }
        return resolved
    }

    func entry(for path: String) -> Entry? {
        guard let target = Self.canonical(path), !target.isEmpty else { return nil }
        return entries.first { $0.checkoutPath == target }
    }

    /// The conversation model for a checkout, creating (and connecting) a
    /// worktree entry on demand. Returns nil for an unusable path, or when the
    /// session limit is reached.
    @discardableResult
    func session(for path: String, create: Bool = true) -> ACPConnectionModel? {
        guard let target = Self.canonical(path), !target.isEmpty else { return nil }
        if let existing = entries.first(where: { $0.checkoutPath == target }) { return existing.model }
        // The shared primary conversation answers for the main checkout even
        // before its entry is registered by `mainProjectDidChange`.
        if let primary, Self.canonical(primary.projectPath) == target { return primary }
        guard create, canAdd else { return nil }
        let model = ACPConnectionModel(defaults: defaults, storageKeySuffix: "." + Self.storageKey(for: target))
        model.workspaceEnvironment = workspaceEnvironment
        let entry = Entry(checkoutPath: target, model: model, isPrimary: false)
        entries.append(entry)
        observe(model)
        selectedID = entry.id
        startSessionHandler(model, target)
        return model
    }

    /// Opens (and selects) a worktree session from the tab strip's menu.
    @discardableResult
    func open(_ path: String) -> ACPConnectionModel? {
        let model = session(for: path, create: true)
        if let entry = entry(for: path) { selectedID = entry.id }
        return model
    }

    func select(_ path: String) {
        guard let target = Self.canonical(path),
              entries.contains(where: { $0.checkoutPath == target }) else { return }
        selectedID = target
    }

    /// Closes a worktree entry and disconnects its agent process. The primary
    /// conversation cannot be closed, only selected.
    func close(_ path: String) {
        guard let target = Self.canonical(path),
              let index = entries.firstIndex(where: { $0.checkoutPath == target && !$0.isPrimary }) else { return }
        let entry = entries.remove(at: index)
        observations[ObjectIdentifier(entry.model)] = nil
        entry.model.disconnect()
        if selectedID == entry.id { selectedID = entries.first?.id }
    }

    // MARK: - Project lifecycle

    /// Main-window project changes: the primary entry follows the project,
    /// worktree entries that belong to another repository are closed.
    func mainProjectDidChange(_ projectPath: String) {
        guard let primary else { return }
        guard let target = Self.canonical(projectPath), !target.isEmpty else {
            for entry in entries where !entry.isPrimary { close(entry.checkoutPath) }
            entries.removeAll { $0.isPrimary }
            selectedID = nil
            return
        }
        if let root = Self.repositoryRoot(for: target) {
            for entry in entries where !entry.isPrimary {
                if Self.repositoryRoot(for: entry.checkoutPath) != root {
                    close(entry.checkoutPath)
                }
            }
        } else {
            for entry in entries where !entry.isPrimary { close(entry.checkoutPath) }
        }
        if let index = entries.firstIndex(where: \.isPrimary) {
            if entries[index].checkoutPath != target {
                entries[index] = Entry(checkoutPath: target, model: primary, isPrimary: true)
            }
        } else {
            entries.append(Entry(checkoutPath: target, model: primary, isPrimary: true))
        }
        if selectedID == nil || !entries.contains(where: { $0.id == selectedID }) {
            selectedID = target
        }
    }

    /// Attaches the primary model to the main window's project. Called when the
    /// agent window appears and when the project changes while it is open; the
    /// shared model's own attach handles the connect/reconnect semantics.
    func attachPrimary(projectPath: String) {
        guard let primary, !projectPath.isEmpty else { return }
        primary.attach(projectPath: projectPath)
    }

    // MARK: - Plumbing

    /// The repository a checkout belongs to. `rev-parse --show-toplevel`
    /// answers a linked worktree's own folder, so follow `--git-common-dir`
    /// to the main checkout instead; both worktrees and the main checkout of
    /// one repository answer the same root.
    private static func repositoryRoot(for path: String) -> String? {
        guard let directory = GitWorktrees.canonical(path),
              FileManager.default.fileExists(atPath: directory) else { return nil }
        let response = CommandRunner.run("/usr/bin/git",
                                          ["-C", directory, "rev-parse", "--git-common-dir"],
                                          environment: ProcessInfo.processInfo.environment, timeout: 10)
        guard response.0 == 0 else { return nil }
        let common = String(data: response.1, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !common.isEmpty else { return nil }
        let absolute = common.hasPrefix("/")
            ? common
            : URL(fileURLWithPath: directory).appendingPathComponent(common)
                .standardizedFileURL.resolvingSymlinksInPath().path
        guard absolute.hasSuffix("/.git") else { return GitWorktrees.canonical(absolute) }
        return GitWorktrees.canonical(String(absolute.dropLast("/.git".count)))
    }

    /// Storage key suffixes are per-checkout so each worktree model keeps its
    /// own agent choice and remembered session in UserDefaults.
    private static func storageKey(for path: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    private func observe(_ model: ACPConnectionModel) {
        var cancellables: Set<AnyCancellable> = []
        model.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        model.$completedPromptCount
            .dropFirst()
            .sink { [weak self, weak model] _ in
                guard let self, let model else { return }
                let checkout = self.entries.first { $0.model === model }?.checkoutPath
                self.onPromptCompleted?(model, checkout)
            }
            .store(in: &cancellables)
        observations[ObjectIdentifier(model)] = AnyCancellable { cancellables.forEach { $0.cancel() } }
    }
}
#endif
