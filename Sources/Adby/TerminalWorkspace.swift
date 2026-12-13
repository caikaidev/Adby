#if os(macOS)
import AppKit
import Combine
import AdbyCore

/// A terminal tab is bound to one checkout: the selected project's primary
/// checkout, or a linked worktree of the same repository. The shell may still
/// `cd` anywhere, but that never changes the tab's identity.
@MainActor
struct CheckoutContext: Equatable, Identifiable, Sendable {
    enum Kind: String, Sendable { case primary, linked }

    let path: String
    let kind: Kind
    let branch: String?
    let head: String?
    let managed: Bool

    var id: String { path }
    var isPrimary: Bool { kind == .primary }

    var displayName: String {
        if let branch, !branch.isEmpty { return branch }
        if let head, !head.isEmpty { return "detached@\(head.prefix(7))" }
        if path.isEmpty { return "main" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func pending() -> CheckoutContext {
        CheckoutContext(path: "", kind: .primary, branch: nil, head: nil, managed: false)
    }
}

/// Tabs own their shells independently of the currently mounted SwiftUI host.
@MainActor
final class TerminalWorkspace: ObservableObject {
    @MainActor struct Session: Identifiable {
        let id = UUID()
        let number: Int
        let controller = EmbeddedTerminalController()
        var context: CheckoutContext
    }

    static let defaultMaximumSessions = 4
    static let maximumSessionsRange = 1...8
    static let maximumSessionsKey = "adby.terminal.maximumSessions"

    @Published private(set) var sessions: [Session]
    @Published private(set) var selectedID: UUID
    @Published private(set) var primaryContext: CheckoutContext?
    @Published private(set) var repositoryRoot = ""
    @Published private(set) var worktrees: [GitWorktree] = []
    @Published private(set) var worktreeMessage = ""
    @Published private(set) var worktreeLoading = false
    /// Change counts come from a cheap `git status --porcelain`; the menu shows
    /// them without switching away from the terminal.
    @Published private(set) var worktreeStatuses: [String: GitWorktreeStatus] = [:]
    @Published private(set) var invalidWorktreePaths: Set<String> = []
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

    private var nextNumber = 2
    private let defaults: UserDefaults
    private var observations: [UUID: AnyCancellable] = [:]
    private var worktreeTask: Task<Void, Never>?
    private var worktreeListBusy = false
    private var worktreeStatusTask: Task<Void, Never>?
    /// Installed by the view that owns the device/project environment. Shared
    /// by every tab, including tabs created with ⌘T from a worktree shell.
    var startSession: ((EmbeddedTerminalController, CheckoutContext) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.maximumSessionsKey) as? Int ?? Self.defaultMaximumSessions
        maximumSessions = min(Self.maximumSessionsRange.upperBound,
                              max(Self.maximumSessionsRange.lowerBound, stored))
        let first = Session(number: 1, context: .pending())
        sessions = [first]
        selectedID = first.id
        observe(first)
    }

    var active: EmbeddedTerminalController {
        sessions.first { $0.id == selectedID }!.controller
    }

    var activeSession: Session {
        sessions.first { $0.id == selectedID } ?? sessions[0]
    }

    // A checkout is still selectable with no available PTY slot.
    @Published private(set) var shellFreeContext: CheckoutContext?
    @Published private var layouts: [String: WorkspaceArrangement] = [:]
    @Published var customTitles: [UUID: String] = [:]
    private var recent: [String: UUID] = [:]

    var activeContext: CheckoutContext? {
        if let shellFreeContext { return shellFreeContext }
        let context = activeSession.context
        return context.path.isEmpty ? primaryContext : context
    }

    var arrangement: WorkspaceArrangement {
        get {
            layouts[activeContext?.path ?? ""] ?? WorkspaceArrangement(shellFreeContext == nil ? .shell(selectedID) : .empty)
        }
        set { layouts[activeContext?.path ?? ""] = newValue }
    }

    var workspaces: [CheckoutContext] {
        var result = [CheckoutContext]()
        if let primaryContext { result.append(primaryContext) }
        for tree in worktrees where !tree.isBare && !tree.isPrunable {
            if tree.isMain, let primaryContext, GitWorktrees.isInside(tree.path, primaryContext.path) { continue }
            if !result.contains(where: { $0.path == tree.path }) {
                result.append(context(for: tree, kind: .linked))
            }
        }
        // A shell that is still running after a project change remains reachable.
        for session in sessions where !session.context.path.isEmpty {
            if !result.contains(where: { $0.path == session.context.path }) { result.append(session.context) }
        }
        return result
    }

    func activateWorkspace(_ context: CheckoutContext) {
        let last = recent[context.path]
        if let existing = sessions.first(where: { $0.id == last && $0.context.path == context.path })
            ?? sessions.first(where: { $0.context.path == context.path }) {
            let previous = layouts[context.path]
            select(existing.id)
            if let previous { arrangement = previous }
        } else if selectOrCreate(context) == nil {
            active.resignFocus()
            shellFreeContext = context
        }
        if case .shell = arrangement.focus { return }
        active.resignFocus()
    }

    func showPane(_ leaf: WorkspaceLeaf, split: Bool? = nil) {
        var next = arrangement
        next.show(leaf, splitStacked: split)
        if case .shell(let id) = leaf { select(id) } else { active.resignFocus() }
        arrangement = next
    }

    func splitTerminal(stacked: Bool) {
        guard let context = activeContext, canAdd else { return }
        var next = arrangement
        guard let controller = add(context: context) else { return }
        next.show(.shell(selectedID), splitStacked: stacked)
        arrangement = next
        startSession?(controller, context)
    }

    func hidePane(_ leaf: WorkspaceLeaf) {
        var next = arrangement
        next.hide(leaf, fallback: shellFreeContext == nil ? .shell(selectedID) : .empty)
        if case .shell(let id) = next.focus { select(id) }
        arrangement = next
    }

    var canAdd: Bool { sessions.count < maximumSessions }

    func context(for id: UUID) -> CheckoutContext? {
        sessions.first { $0.id == id }?.context
    }

    func context(for controller: EmbeddedTerminalController) -> CheckoutContext? {
        sessions.first { $0.controller === controller }?.context
    }

    /// Called when the toolbar project is selected or restored. The first tab
    /// adopts the new primary checkout; linked tabs are reconciled separately
    /// when a project switch actually needs to close them.
    func configure(projectPath: String) {
        guard let path = GitWorktrees.canonical(projectPath) else {
            primaryContext = nil
            worktrees = []
            worktreeMessage = ""
            return
        }
        let previousPath = primaryContext?.path
        if previousPath != path {
            shellFreeContext = nil
            layouts.removeAll()
            recent.removeAll()
        }
        let context = CheckoutContext(path: path, kind: .primary, branch: nil, head: nil,
                                      managed: false)
        primaryContext = context
        for index in sessions.indices where !sessions[index].controller.hasRunningJob &&
            (sessions[index].context.path.isEmpty ||
                (sessions[index].context.kind == .primary && sessions[index].context.path != path)) {
            sessions[index].context = context
        }
        if previousPath != path {
            worktrees = []
            repositoryRoot = ""
            worktreeMessage = ""
            worktreeStatuses = [:]
            invalidWorktreePaths = []
            reloadWorktrees(repository: path)
        }
    }

    func setContext(_ context: CheckoutContext, for id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].context = context
        objectWillChange.send()
    }

    func setContext(_ context: CheckoutContext, for controller: EmbeddedTerminalController) {
        guard let index = sessions.firstIndex(where: { $0.controller === controller }) else { return }
        sessions[index].context = context
        objectWillChange.send()
    }

    /// Fresh working directories for directory choices. Only checkout roots are
    /// offered now; a shell that `cd`-ed elsewhere cannot silently introduce an
    /// external repository. Agent conversation directories and the review's
    /// remembered fix checkout join the choices for review sends.
    func directoryContext(projectPath: String,
                          agentSessionPaths: [String] = [],
                          rememberedPath: String? = nil) -> WorkspaceDirectoryContext {
        var directories: [WorkspaceTerminalDirectory] = []
        for session in sessions where session.controller.isRunning && !session.context.path.isEmpty {
            directories.append(.init(number: session.number, path: session.context.path))
        }
        return WorkspaceDirectoryResolver.context(
            projectPath: projectPath,
            terminals: directories,
            agentSessionPaths: agentSessionPaths,
            preferredPath: activeContext?.path,
            rememberedPath: rememberedPath
        )
    }

    @discardableResult
    func add(context: CheckoutContext? = nil) -> EmbeddedTerminalController? {
        guard canAdd else { return nil }
        let checkout = context ?? activeContext ?? primaryContext ?? .pending()
        let session = Session(number: nextNumber, context: checkout)
        nextNumber += 1
        observe(session)
        sessions.append(session)
        select(session.id)
        return session.controller
    }

    func select(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        active.resignFocus()
        selectedID = id
        shellFreeContext = nil
        recent[activeSession.context.path] = id
        arrangement.show(.shell(id))
        active.applyPreferences()
        active.focus()
    }

    func close(_ id: UUID) {
        guard sessions.count > 1, let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let path = sessions[index].context.path
        // Stay in this checkout and keep the usual left-neighbour selection.
        let sibling = sessions[..<index].last(where: { $0.context.path == path })
            ?? sessions.dropFirst(index + 1).first(where: { $0.context.path == path })
        let preserve = shellFreeContext
        let closedActive = selectedID == id
        sessions[index].controller.stop()
        observations[id] = nil
        if selectedID == id {
            selectedID = sibling?.id ?? sessions[index == 0 ? 1 : index - 1].id
        }
        sessions.remove(at: index)
        customTitles[id] = nil
        if recent[path] == id { recent[path] = sibling?.id }
        layouts[path]?.hide(.shell(id), fallback: sibling.map { .shell($0.id) } ?? .empty)
        if closedActive, preserve == nil, sibling == nil, let layout = layouts[path],
           layout.tree.leaves.contains(where: { $0 != .empty }) {
            shellFreeContext = workspaces.first(where: { $0.path == path })
        }
        if closedActive, preserve == nil, case .shell(let focused) = arrangement.focus,
           sessions.contains(where: { $0.id == focused }) { selectedID = focused }
        active.applyPreferences()
    }

    func stopAll() {
        sessions.forEach { $0.controller.stop() }
    }

    // MARK: Worktrees

    /// Loads the worktree list. `showsLoading` keeps the spinner off for the
    /// periodic background refresh, so the manage sheet does not flicker.
    /// The periodic refresh also skips while a previous load is still running
    /// so a slow repository cannot livelock; explicit user actions always
    /// supersede an in-flight load and take over the busy flag.
    func reloadWorktrees(repository: String, showsLoading: Bool = true) {
        guard let root = GitWorktrees.canonical(repository) else { return }
        guard showsLoading || !worktreeListBusy else { return }
        worktreeListBusy = true
        if showsLoading { worktreeLoading = true }
        worktreeTask?.cancel()
        worktreeTask = Task { [weak self] in
            let result: Result<[GitWorktree], Error>
            do {
                let list = try await Task.detached(priority: .userInitiated) {
                    try GitWorktrees.list(repository: root)
                }.value
                result = .success(list)
            } catch {
                result = .failure(error)
            }
            // A cancelled task was superseded; the newer load owns the flag.
            guard !Task.isCancelled, let self else { return }
            self.worktreeListBusy = false
            switch result {
            case .success(let list):
                self.applyWorktrees(list, repository: root)
            case .failure(let error):
                self.worktrees = []
                self.worktreeLoading = false
                self.worktreeStatuses = [:]
                self.invalidWorktreePaths = []
                self.worktreeMessage = error.localizedDescription
                DiagnosticLog.shared.warning("terminal", "Worktree list failed for \(root): \(error.localizedDescription)")
                self.reconcileSessionContexts()
            }
        }
    }

    func createWorktree(branch: String, base: String, createBranch: Bool,
                        copyFiles: [String]) async throws -> CheckoutContext {
        let repository = worktreeRepository
        guard !repository.isEmpty else {
            throw GitWorktrees.Failure(message: L("Choose a Git repository first."))
        }
        let proposed = GitWorktrees.proposedPath(repository: repository, branch: branch)
        let created = try await Task.detached(priority: .userInitiated) {
            let worktree = try GitWorktrees.add(repository: repository, path: proposed,
                                               branch: branch, base: base,
                                               createBranch: createBranch)
            if !copyFiles.isEmpty {
                try GitWorktrees.copyLocalFiles(repository: repository, to: worktree.path, names: copyFiles)
            }
            return worktree
        }.value
        reloadWorktrees(repository: repository)
        return context(for: created, kind: .linked)
    }

    func removeWorktree(_ worktree: GitWorktree) async throws {
        let repository = worktreeRepository
        guard !repository.isEmpty else {
            throw GitWorktrees.Failure(message: L("Choose a Git repository first."))
        }
        for session in sessions where GitWorktrees.canonical(session.context.path) ==
            GitWorktrees.canonical(worktree.path) {
            guard !session.controller.isRunning else {
                throw GitWorktrees.Failure(message: L("Close the terminal in this worktree first."))
            }
        }
        try await Task.detached(priority: .userInitiated) {
            try GitWorktrees.remove(repository: repository, path: worktree.path)
        }.value
        reloadWorktrees(repository: repository)
    }

    func pruneWorktrees() async throws {
        let repository = worktreeRepository
        guard !repository.isEmpty else {
            throw GitWorktrees.Failure(message: L("Choose a Git repository first."))
        }
        try await Task.detached(priority: .userInitiated) {
            try GitWorktrees.prune(repository: repository)
        }.value
        reloadWorktrees(repository: repository)
    }

    func worktree(for path: String) -> GitWorktree? {
        let target = GitWorktrees.canonical(path)
        return worktrees.first { GitWorktrees.canonical($0.path) == target }
    }

    func status(for path: String) -> GitWorktreeStatus? {
        guard let key = GitWorktrees.canonical(path) else { return nil }
        return worktreeStatuses[key]
    }

    func isInvalid(_ path: String) -> Bool {
        guard let key = GitWorktrees.canonical(path) else { return false }
        return invalidWorktreePaths.contains(key)
    }

    func refreshWorktreeStatuses() {
        guard !worktrees.isEmpty else {
            worktreeStatuses = [:]
            invalidWorktreePaths = []
            return
        }
        worktreeStatusTask?.cancel()
        let paths = worktrees.map(\.path)
        worktreeStatusTask = Task { [weak self] in
            var statuses: [String: GitWorktreeStatus] = [:]
            var invalid: Set<String> = []
            for path in paths {
                guard !Task.isCancelled else { return }
                guard let key = GitWorktrees.canonical(path) else { continue }
                do {
                    let status = try await Task.detached(priority: .utility) {
                        try GitWorktrees.status(path: path)
                    }.value
                    statuses[key] = status
                } catch {
                    invalid.insert(key)
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.worktreeStatuses = statuses
            self.invalidWorktreePaths = invalid
        }
    }

    /// Select the terminal bound to a checkout, or create its first terminal.
    @discardableResult
    func selectOrCreate(_ context: CheckoutContext) -> Session? {
        let target = GitWorktrees.canonical(context.path)
        if let existing = sessions.first(where: { GitWorktrees.canonical($0.context.path) == target }) {
            select(existing.id)
            return existing
        }
        guard let controller = add(context: context) else { return nil }
        startSession?(controller, context)
        return sessions.first { $0.controller === controller }
    }

    func sessions(in context: CheckoutContext) -> [Session] {
        let target = GitWorktrees.canonical(context.path)
        return sessions.filter { GitWorktrees.canonical($0.context.path) == target }
            .sorted { $0.number < $1.number }
    }

    func context(for worktree: GitWorktree, kind: CheckoutContext.Kind) -> CheckoutContext {
        let worktreePath = GitWorktrees.canonical(worktree.path) ?? worktree.path
        let path = kind == .primary && worktree.isMain ? (primaryContext?.path ?? worktreePath) : worktreePath
        return CheckoutContext(path: path, kind: kind, branch: worktree.branch, head: worktree.head,
                               managed: GitWorktrees.isInside(GitWorktrees.managedRoot, worktreePath))
    }

    /// Git top-level of the currently selected project. The toolbar project may
    /// be an Android module inside it, but worktrees belong to the repository.
    private var worktreeRepository: String {
        repositoryRoot.isEmpty
            ? (primaryContext?.path ?? sessions.first?.context.path ?? "")
            : repositoryRoot
    }

    private func applyWorktrees(_ list: [GitWorktree], repository: String) {
        worktrees = list
        if let current = shellFreeContext, let tree = list.first(where: { $0.path == current.path }) {
            shellFreeContext = context(for: tree, kind: current.kind)
        }
        if let main = list.first(where: { $0.isMain }) ?? list.first {
            repositoryRoot = GitWorktrees.canonical(main.path) ?? main.path
        }
        worktreeLoading = false
        worktreeMessage = list.isEmpty ? L("This repository has no worktrees.") : ""
        DiagnosticLog.shared.info("terminal", "Worktrees refreshed · \(repositoryRoot) · \(list.count) · primary \(primaryContext?.path ?? "none")")
        reconcileSessionContexts()
        refreshWorktreeStatuses()
    }

    /// The selected project can be a module inside the repository. Keep its path
    /// for the shell, but take branch/head from the main worktree entry, and
    /// match linked tabs by checkout path.
    private func reconcileSessionContexts() {
        let mainWorktree = worktrees.first(where: { $0.isMain })
        for index in sessions.indices {
            if sessions[index].context.isPrimary {
                let path = sessions[index].context.path
                let source = worktrees.first { GitWorktrees.canonical($0.path) == GitWorktrees.canonical(path) }
                    ?? mainWorktree
                guard let source else { continue }
                sessions[index].context = CheckoutContext(
                    path: path, kind: .primary,
                    branch: source.branch, head: source.head, managed: false)
                continue
            }
            guard let path = GitWorktrees.canonical(sessions[index].context.path),
                  let worktree = worktrees.first(where: { GitWorktrees.canonical($0.path) == path }) else { continue }
            sessions[index].context = context(for: worktree, kind: .linked)
        }
        if let mainWorktree {
            let path = primaryContext?.path ?? sessions.first(where: { $0.context.isPrimary })?.context.path
            if let path {
                let source = worktrees.first { GitWorktrees.canonical($0.path) == GitWorktrees.canonical(path) }
                    ?? mainWorktree
                primaryContext = CheckoutContext(path: path, kind: .primary,
                                                 branch: source.branch,
                                                 head: source.head, managed: false)
            }
        }
        objectWillChange.send()
    }

    private func observe(_ session: Session) {
        let id = session.id
        session.controller.container.onSelectTerminal = { [weak self] index in
            guard let self else { return }
            let tabs = self.sessions.filter { $0.context.path == (self.activeContext?.path ?? "") }
            guard tabs.indices.contains(index) else { return }
            self.select(tabs[index].id)
        }
        session.controller.container.onNewTerminal = { [weak self, weak controller = session.controller] in
            guard let self, let controller,
                  let context = self.context(for: controller) ?? self.activeContext,
                  let new = self.add(context: context) else { return }
            self.startSession?(new, context)
        }
        session.controller.onProcessExit = { [weak self, weak controller = session.controller] in
            // Drive-launched command tabs keep their final screen as evidence.
            guard controller?.exitPolicy != .keepTab else { return }
            // close already preserves the final tab, including its exit output
            // and restart action, and keeps selection on background-tab exits.
            self?.close(id)
        }
        observations[session.id] = session.controller.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
}
#endif
