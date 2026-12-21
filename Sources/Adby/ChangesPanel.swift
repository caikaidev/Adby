#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

@MainActor
final class ChangesModel: ObservableObject {
    @Published private(set) var snapshot = GitChanges.Snapshot()
    @Published private(set) var selected: GitChanges.Entry?
    @Published private(set) var preview = GitChanges.Preview()
    @Published private(set) var status = ""
    @Published private(set) var loading = false
    @Published private(set) var loadingPreview = false
    @Published private(set) var loadFailed = false
    @Published private(set) var repository = ""
    @Published private(set) var checkedPaths: Set<String> = []
    @Published private(set) var changeCount = 0
    /// Continuous review previews keyed by entry id. Sections ask for their own
    /// file, so a refresh never starts one Git process per changed file at once.
    @Published private(set) var filePreviews: [String: GitChanges.Preview] = [:]
    @Published private(set) var filePreviewLoads: Set<String> = []
    /// Bumped after every scan; visible review sections re-read their preview.
    @Published private(set) var previewRevision = 0
    /// Hunk anchor for the inline and full-screen diff; restored per checkout.
    @Published var hunk = 0
    private var checksByRepository: [String: Set<String>] = [:]
    private var selectedByRepository: [String: String] = [:]
    private var hunkBySelection: [String: Int] = [:]
    @Published var commitMessage = "" {
        didSet { if !repository.isEmpty { drafts[repository] = commitMessage } }
    }
    @Published var skipPrePushHook = false
    @Published private(set) var actionTitle = ""
    @Published private(set) var actionRepository = ""
    @Published private(set) var isPerformingAction = false
    struct PushConfirmation: Identifiable {
        let target: GitActions.PushTarget
        let skipHook: Bool
        var id: UUID { target.id }
    }
    @Published var pendingPush: PushConfirmation?
    @Published var pendingRollback: GitChanges.Entry?
    /// The running (or most recent) interactive hook. Kept after completion so
    /// the sidebar can reopen its review and output.
    @Published var hookReview: HookReviewSession?
    @Published private(set) var actionResults: [String: GitActions.Result] = [:]
    private var drafts: [String: String] = [:]
    // Writes are never cancelled by hiding the panel, refreshing or changing
    // projects. The captured repository remains the target until completion.
    private let actions = DispatchQueue(label: "adby.git-actions", qos: .userInitiated)
    private var roots: [String] = []
    private var environment: [String: String] = [:]
    private var active = false
    private var epoch = 0
    private var previewEpoch = 0
    private let scans = LatestWorkQueue()
    private let loads = LatestWorkQueue()
    private let filePreviewQueue = DispatchQueue(label: "adby.changes-previews", qos: .utility)
    private var filePreviewTokens: [String: CommandCancellation] = [:]
    private var refreshTimer: Timer?
    private var countTimer: Timer?
    private var countTask: Task<Void, Never>?
    private var scanning = false
    private var previewInFlight = false

    deinit {
        refreshTimer?.invalidate()
        countTimer?.invalidate()
        countTask?.cancel()
    }

    func configure(roots: [String], active: Bool, environment: [String: String] = [:]) {
        let changedEnvironment = !environment.isEmpty && self.environment != environment
        if !environment.isEmpty { self.environment = environment }
        guard self.roots != roots || self.active != active || changedEnvironment else { return }
        let changedProject = self.roots != roots
        self.roots = roots; self.active = active
        cancel()
        if changedProject {
            if let previous = selected {
                selectedByRepository[previous.repository] = previous.id
                hunkBySelection[previous.id] = hunk
            }
            snapshot = .init(); selected = nil; preview = .init(); changeCount = 0
            loadFailed = false
            chooseRepository("")
        }
        if !active { pendingPush = nil }
        countTimer?.invalidate()
        let counter = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCountAutomatically() }
        }
        countTimer = counter
        RunLoop.main.add(counter, forMode: .common)
        if active {
            refresh()
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshAutomatically() }
            }
            refreshTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            refreshCountAutomatically()
        }
    }
    func cancel() {
        pendingRollback = nil
        refreshTimer?.invalidate(); refreshTimer = nil; scanning = false
        countTimer?.invalidate(); countTimer = nil
        countTask?.cancel(); countTask = nil
        scans.cancel(); loads.cancel(); epoch += 1; previewEpoch += 1
        loading = false; loadingPreview = false; previewInFlight = false
        filePreviewTokens.values.forEach { $0.cancel() }
        filePreviewTokens.removeAll()
        filePreviewLoads.removeAll()
        filePreviews.removeAll()
    }
    func refreshAutomatically() {
        guard !scanning, !previewInFlight, !isPerformingAction, pendingPush == nil, pendingRollback == nil else { return }
        refresh(background: true)
    }

    /// While the terminal or split view is showing, keep only the file count
    /// fresh. This uses `git status --porcelain` and never rebuilds a preview.
    private func refreshCountAutomatically() {
        guard !active, !roots.isEmpty, countTask == nil else { return }
        let root = roots[0], request = epoch
        countTask = Task { [weak self] in
            let status = try? await Task.detached(priority: .utility) {
                try GitWorktrees.status(path: root)
            }.value
            guard !Task.isCancelled, let self else { return }
            guard self.epoch == request, !self.active else { self.countTask = nil; return }
            if let status { self.changeCount = status.changedCount }
            self.countTask = nil
        }
    }
    func refresh(background: Bool = false) {
        guard active else { return }
        scans.cancel(); loads.cancel(); epoch += 1; previewEpoch += 1
        loadingPreview = false; previewInFlight = false
        guard !roots.isEmpty else { status = L("Select a project first"); return }
        let roots = roots, request = epoch
        scanning = true
        if !background { loading = true; status = L("Loading…") }
        scans.submit { [weak self] token in
            do {
                let snapshot = try GitChanges.scan(roots: roots, cancellation: token)
                Task { @MainActor in
                    guard let self, self.active, self.epoch == request, !token.isCancelled else { return }
                    self.snapshot = snapshot; self.loading = false; self.scanning = false
                    self.loadFailed = false
                    if !snapshot.repositories.contains(self.repository) {
                        self.chooseRepository(snapshot.repositories.first ?? "")
                    }
                    self.reconcileChecks()
                    self.updateStatus()
                    self.updateChangeCount()
                    let valid = Set(snapshot.entries.map(\.id))
                    for id in self.filePreviewTokens.keys where !valid.contains(id) {
                        self.filePreviewTokens.removeValue(forKey: id)?.cancel()
                        self.filePreviewLoads.remove(id)
                        self.filePreviews.removeValue(forKey: id)
                    }
                    self.previewRevision += 1
                    let entries = snapshot.entries.filter { $0.repository == self.repository }
                    let retained = entries.first { $0.id == self.selected?.id }
                    let remembered = self.selectedByRepository[self.repository].flatMap { id in
                        entries.first { $0.id == id }
                    }
                    self.select(retained ?? remembered ?? entries.first,
                                preservingPreview: background && retained != nil)
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    guard let self, self.epoch == request, !token.isCancelled else { return }
                    self.loading = false; self.scanning = false; self.status = message
                    self.loadFailed = true
                    if background { return }
                    self.snapshot = .init(); self.select(nil); self.chooseRepository("")
                }
            }
        }
    }
    func select(_ entry: GitChanges.Entry?, preservingPreview: Bool = false) {
        if let previous = selected {
            selectedByRepository[previous.repository] = previous.id
            hunkBySelection[previous.id] = hunk
        }
        loads.cancel(); previewEpoch += 1
        let preserve = preservingPreview && selected?.id == entry?.id
        if let entry, entry.id != selected?.id {
            hunk = hunkBySelection[entry.id] ?? 0
        }
        selected = entry
        if !preserve { preview = .init() }
        loadingPreview = false; previewInFlight = false
        guard active, let entry else { return }
        previewInFlight = true
        loadingPreview = !preserve
        let request = previewEpoch
        loads.submit(delay: 0) { [weak self] token in
            do {
                let preview = try GitChanges.preview(entry, cancellation: token)
                Task { @MainActor in
                    guard let self, self.active, self.previewEpoch == request, !token.isCancelled else { return }
                    if self.preview.rows != preview.rows || self.preview.notice != preview.notice {
                        self.preview = preview
                    }
                    self.loadingPreview = false; self.previewInFlight = false
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    guard let self, self.previewEpoch == request, !token.isCancelled else { return }
                    self.preview.notice = message; self.loadingPreview = false; self.previewInFlight = false
                }
            }
        }
    }

    /// Loads one file's diff for the continuous review column. Sections ask when
    /// they appear and after each scan, so only files near the viewport run Git
    /// and a slow diff never blocks the rest of the list.
    func requestFilePreview(_ entry: GitChanges.Entry, force: Bool = false) {
        guard active, entry.repository == repository else { return }
        let id = entry.id
        guard !filePreviewLoads.contains(id), force || filePreviews[id] == nil else { return }
        let token = CommandCancellation()
        filePreviewTokens[id] = token
        filePreviewLoads.insert(id)
        filePreviewQueue.async { [weak self] in
            let preview: GitChanges.Preview
            do {
                preview = try GitChanges.preview(entry, cancellation: token)
            } catch {
                preview = GitChanges.Preview(notice: error.localizedDescription)
            }
            Task { @MainActor [weak self] in
                guard let self, self.filePreviewTokens[id] === token else { return }
                self.filePreviewTokens[id] = nil
                self.filePreviewLoads.remove(id)
                guard !token.isCancelled else { return }
                if self.filePreviews[id]?.rows != preview.rows
                    || self.filePreviews[id]?.notice != preview.notice {
                    self.filePreviews[id] = preview
                }
            }
        }
    }

    func adjacentDiff(by offset: Int) -> GitChanges.Entry? {
        guard active, selected != nil, !loading, offset == -1 || offset == 1 else { return nil }
        let entries = snapshot.entries.filter { $0.repository == repository }
        guard let index = entries.firstIndex(where: { $0.id == selected?.id }),
              entries.indices.contains(index + offset) else { return nil }
        return entries[index + offset]
    }
    func moveDiff(by offset: Int) {
        guard let entry = adjacentDiff(by: offset) else { return }
        // select cancels the previous load; repeated keys never show stale diffs.
        select(entry)
    }

    private func updateChangeCount() {
        changeCount = Set(snapshot.entries.filter { $0.repository == repository }.map(\.path)).count
    }

    var isClean: Bool {
        !roots.isEmpty && !loading && !loadFailed && !isPerformingAction &&
        snapshot.unavailableRoots.isEmpty && changeCount == 0
    }

    /// True when the repository has staged edits outside the current selection;
    /// the commit form must say so to avoid implying a wider scope.
    var hasStagedOutsideSelection: Bool {
        snapshot.entries.contains { $0.repository == repository && $0.area == .staged && !checkedPaths.contains($0.path) }
    }

    var canCommit: Bool {
        active && !loading && !isPerformingAction && pendingPush == nil && pendingRollback == nil &&
        !repository.isEmpty && !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !commitMessage.contains("\0") && commitMessage.utf8.count <= 65_536 &&
        !checkedPaths.isEmpty && checkedPaths.isSubset(of: selectablePaths) &&
        !snapshot.entries.contains { $0.repository == repository && $0.area == .conflict }
    }
    var canPush: Bool { active && !loading && !isPerformingAction && pendingPush == nil && pendingRollback == nil && !repository.isEmpty }

    func canPerform(_ action: GitActions.FileAction, entry: GitChanges.Entry) -> Bool {
        active && !loading && !isPerformingAction && pendingPush == nil && pendingRollback == nil &&
        entry.repository == repository && snapshot.entries.contains(entry) && entry.area != .conflict &&
        (action != .unstage || entry.area == .staged) &&
        (action != .rollback || entry.area != .untracked) &&
        (action != .add || entry.area == .unstaged || entry.area == .untracked)
    }
    func requestRollback(_ entry: GitChanges.Entry) {
        guard canPerform(.rollback, entry: entry) else { return }
        pendingRollback = entry
    }
    func confirmRollback(_ entry: GitChanges.Entry) {
        pendingRollback = nil
        performFileAction(.rollback, entry: entry)
    }
    func performFileAction(_ action: GitActions.FileAction, entry: GitChanges.Entry) {
        guard canPerform(action, entry: entry) else { return }
        beginAction(L("Updating file…"), repository: entry.repository)
        actions.async {
            let result = GitActions.perform(action, entry: entry)
            Task { @MainActor in self.finishAction(result, repository: entry.repository) }
        }
    }

    var selectablePaths: Set<String> {
        Set(snapshot.entries.filter { $0.repository == repository && $0.area != .conflict }.map(\.path))
    }
    var allFilesChecked: Bool { !selectablePaths.isEmpty && selectablePaths.isSubset(of: checkedPaths) }
    func setChecked(_ checked: Bool, entry: GitChanges.Entry) {
        guard !isPerformingAction, !loading, entry.repository == repository,
              entry.area != .conflict, selectablePaths.contains(entry.path) else { return }
        if checked { checkedPaths.insert(entry.path) } else { checkedPaths.remove(entry.path) }
        checksByRepository[repository] = checkedPaths
    }
    func setAllChecked(_ checked: Bool) {
        guard !isPerformingAction, !loading, !repository.isEmpty else { return }
        checkedPaths = checked ? selectablePaths : []
        checksByRepository[repository] = checkedPaths
    }
    private func reconcileChecks() {
        checkedPaths.formIntersection(selectablePaths)
        if !repository.isEmpty { checksByRepository[repository] = checkedPaths }
    }
    func chooseRepository(_ repository: String) {
        guard self.repository != repository else { return }
        if let previous = selected { selectedByRepository[previous.repository] = previous.id }
        pendingRollback = nil
        self.repository = repository
        checkedPaths = checksByRepository[repository] ?? []
        reconcileChecks()
        commitMessage = drafts[repository] ?? ""
        skipPrePushHook = false; pendingPush = nil
        let entries = snapshot.entries.filter { $0.repository == repository }
        let remembered = selectedByRepository[repository].flatMap { id in entries.first { $0.id == id } }
        select(remembered ?? entries.first)
        updateChangeCount()
        if !loading, !snapshot.repositories.isEmpty { updateStatus() }
    }
    private func updateStatus() {
        let count = Set(snapshot.entries.filter { $0.repository == repository }.map(\.path)).count
        status = snapshot.unavailableRoots.isEmpty ? L("%@ changes", count) :
            L("%@ changes · some source roots are not available Git repositories", count)
    }
    private func beginAction(_ title: String, repository: String) {
        isPerformingAction = true; actionTitle = title; actionRepository = repository
        actionResults[repository] = nil
    }
    private func finishAction(_ result: GitActions.Result, repository: String) {
        actionResults[repository] = result
        isPerformingAction = false
        if active { refresh() }
    }
    func commit() {
        guard canCommit else { return }
        let target = repository, message = commitMessage, paths = checkedPaths.sorted()
        beginAction(L("Staging and committing…"), repository: target)
        let session = hookSession(purpose: .commit, repository: target,
                                  detail: L("%@ files selected", paths.count),
                                  names: GitHooks.commitNames)
        let executor = Self.executor(session)
        actions.async {
            let result = GitActions.commitSelected(repository: target, message: message, paths: paths,
                                                   execute: executor)
            Task { @MainActor in
                if result.succeeded {
                    self.checksByRepository[target]?.subtract(paths)
                    if self.repository == target { self.checkedPaths = self.checksByRepository[target] ?? [] }
                }
                if result.succeeded, self.drafts[target] == message {
                    self.drafts[target] = ""
                    if self.repository == target { self.commitMessage = "" }
                }
                session?.complete(result)
                self.finishAction(result, repository: target)
            }
        }
    }
    func preparePush() {
        guard canPush else { return }
        let target = repository, skip = skipPrePushHook
        skipPrePushHook = false
        beginAction(L("Checking push target…"), repository: target)
        actions.async {
            do {
                let pending = try GitActions.preparePush(repository: target)
                Task { @MainActor in
                    self.isPerformingAction = false
                    if self.active, self.repository == target {
                        self.pendingPush = PushConfirmation(target: pending, skipHook: skip)
                    }
                }
            } catch {
                let result = GitActions.Result(succeeded: false, output: error.localizedDescription)
                Task { @MainActor in self.finishAction(result, repository: target) }
            }
        }
    }
    func confirmPush(_ confirmation: PushConfirmation) {
        let target = confirmation.target, skip = confirmation.skipHook
        guard active, !isPerformingAction, repository == target.repository else { return }
        pendingPush = nil; skipPrePushHook = false
        beginAction(L("Pushing…"), repository: target.repository)
        if skip { hookReview = nil }
        let session = skip ? nil : hookSession(purpose: .push, repository: target.repository,
            detail: pushDetail(target), names: GitHooks.pushNames)
        let executor = Self.executor(session)
        actions.async {
            let result = GitActions.push(target, skipPrePushHook: skip, execute: executor)
            Task { @MainActor in
                session?.complete(result)
                self.finishAction(result, repository: target.repository)
            }
        }
    }

    private func hookSession(purpose: HookReviewSession.Purpose, repository: String,
                             detail: String, names: Set<String>) -> HookReviewSession? {
        // Detection stays inside the selected repository. `.unknown` still uses
        // the PTY, but opens the panel only when the hook actually asks
        // something, because a global hooksPath would otherwise pop it for every
        // operation even when no hook exists in this repository.
        let availability = GitHooks.availability(repository: repository, names: names)
        guard availability != .none else {
            // A new non-hook action must not leave the previous review looking
            // like part of the current operation.
            hookReview = nil
            return nil
        }
        let session = HookReviewSession(purpose: purpose, repository: repository,
                                        detail: detail, environment: environment)
        hookReview = session
        if purpose == .push, case .hooks(let found) = availability, found.contains("pre-push") {
            session.presentImmediately()
        }
        return session
    }

    private static func executor(_ session: HookReviewSession?) -> GitCommandExecution? {
        guard let session else { return nil }
        return { repository, arguments, timeout in
            session.execute(repository, arguments: arguments, timeout: timeout)
        }
    }

    private func pushDetail(_ target: GitActions.PushTarget) -> String {
        let ref = target.remoteRef.replacingOccurrences(of: "refs/heads/", with: "")
        return "\(target.branch) → \(target.remote)/\(ref) · HEAD \(String(target.head.prefix(12)))"
    }
}

struct HookReviewStatusRow: View {
    @ObservedObject var review: HookReviewSession

    var body: some View {
        Button { review.isPresented = true } label: {
            HStack(spacing: 6) {
                if review.isRunning { ProgressView().controlSize(.small) }
                Label(title, systemImage: review.isRunning ? "text.magnifyingglass" :
                      (review.succeeded ? "checkmark.circle" : "exclamationmark.triangle"))
                    .font(.caption)
                    .foregroundStyle(review.isRunning ? Theme.secondaryText :
                                     (review.succeeded ? Theme.success : Theme.warning))
                    .lineLimit(1)
            }
        }
        .buttonStyle(.borderless)
        .help(L("Show the hook review and its output"))
        .accessibilityIdentifier("git.hook.review.open")
    }

    private var title: String {
        if review.isRunning {
            return review.prompt == nil ? L("Hook review running…") : L("Hook is waiting for an answer…")
        }
        if review.wasStopped || review.wasTimedOut { return L("Hook review stopped") }
        if review.succeeded { return L("Hook review succeeded") }
        if review.wasDeclined { return L("Hook review declined") }
        return L("Hook review failed")
    }
}

struct GitFileMenu: View {
    @ObservedObject var model: ChangesModel
    let entry: GitChanges.Entry

    var body: some View {
        Button(L("Show Diff")) { model.select(entry) }
        Button(L("Open source preview")) { SourceBrowser.shared.open(path: entry.absolutePath, line: 1) }
            .disabled(!FileManager.default.fileExists(atPath: entry.absolutePath))
        Button(L("Reveal in Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.absolutePath)])
        }
        Menu(L("Copy Path")) {
            Button(L("Absolute Path")) { copy(entry.absolutePath) }
            Button(L("Repository-relative Path")) { copy(entry.path) }
        }
        Divider()
        Button(L("Add (Stage)")) { model.performFileAction(.add, entry: entry) }
            .disabled(!model.canPerform(.add, entry: entry))
        Button(L("Unstage")) { model.performFileAction(.unstage, entry: entry) }
            .disabled(!model.canPerform(.unstage, entry: entry))
        Button(L("Rollback…"), role: .destructive) { model.requestRollback(entry) }
            .disabled(!model.canPerform(.rollback, entry: entry))
        Divider()
        Button(L("Refresh")) { model.refresh() }
            .disabled(model.isPerformingAction)
    }
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct RollbackAlert: ViewModifier {
    @ObservedObject var model: ChangesModel
    func body(content: Content) -> some View {
        content.alert(L("Rollback file changes?"), isPresented: Binding(
            get: { model.pendingRollback != nil }, set: { if !$0 { model.pendingRollback = nil } }
        ), presenting: model.pendingRollback) { entry in
            Button(L("Rollback"), role: .destructive) { model.confirmRollback(entry) }
            Button(L("Cancel"), role: .cancel) { model.pendingRollback = nil }
        } message: { entry in
            Text(L("Repository: %@\nFile: %@\n\nRestore tracked files to HEAD, discarding both staged and unstaged edits. This cannot be undone here. Newly added files will only be unstaged and kept on disk.", entry.repository, entry.path))
        }
    }
}

struct ChangesDiffContent: View {
    @ObservedObject var model: ChangesModel
    @ObservedObject var fullscreen: DiffFullscreenController
    var expanded = false
    private var hunk: Int {
        get { fullscreen.hunk }
        nonmutating set { fullscreen.hunk = newValue }
    }
    private var hunks: [Int] { model.preview.rows.filter { $0.header && $0.oldText.hasPrefix("@@") }.map(\.id) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.selected?.area.title ?? L("Changes")).font(.headline)
                Spacer()
                Button { model.moveDiff(by: -1) } label: { Image(systemName: "arrow.up") }
                    .disabled(model.adjacentDiff(by: -1) == nil)
                    .help(L("Previous file (↑)")).accessibilityLabel(L("Previous file (↑)"))
                Button { model.moveDiff(by: 1) } label: { Image(systemName: "arrow.down") }
                    .disabled(model.adjacentDiff(by: 1) == nil)
                    .help(L("Next file (↓)")).accessibilityLabel(L("Next file (↓)"))
                Button {
                    if expanded { fullscreen.restore() } else { fullscreen.present(model: model) }
                } label: {
                    Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .disabled(fullscreen.transitioning)
                .help(expanded ? L("Exit diff full screen") : L("Show diff full screen"))
                .accessibilityLabel(expanded ? L("Exit diff full screen") : L("Show diff full screen"))
                .accessibilityIdentifier("git.diff.fullscreen")
                .keyboardShortcut("f", modifiers: [.command, .control])
                Button(L("Done")) { fullscreen.close() }
                    .keyboardShortcut(.cancelAction)
            }.padding(10)
            Divider()
            diff
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
        .background(DiffFileKeys(model: model, fullscreen: expanded ? nil : fullscreen))
        .onExitCommand { fullscreen.close() }
        .onChange(of: model.selected?.id) { hunk = 0 }
    }
    private var diff: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.selected?.path ?? L("Select a changed file"))
                    .font(.caption).lineLimit(1).truncationMode(.head)
                    .help(model.selected?.absolutePath ?? "")
                Spacer()
                Button(L("Open source preview")) {
                    guard let entry = model.selected else { return }
                    let row = hunks.indices.contains(hunk) ? hunks[hunk] : 0
                    let line = model.preview.rows.dropFirst(row).compactMap(\.newLine).first ?? 1
                    SourceBrowser.shared.open(path: entry.absolutePath, line: line)
                }.disabled(model.selected == nil || model.selected?.status == "D")
            }.padding(6)
            if model.loadingPreview {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.preview.notice.isEmpty {
                ScrollView {
                    Text(model.preview.notice).textSelection(.enabled).padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        HStack {
                            Text(model.selected?.area == .staged ? "HEAD" :
                                (model.selected?.area == .untracked ? "—" : L("Index")))
                            Spacer()
                            Button { hunk = max(0, hunk - 1); jump(proxy) } label: { Image(systemName: "chevron.up") }
                                .disabled(hunks.isEmpty || hunk == 0).help(L("Previous change"))
                                .accessibilityLabel(L("Previous change"))
                            Button { hunk = min(hunks.count - 1, hunk + 1); jump(proxy) } label: { Image(systemName: "chevron.down") }
                                .disabled(hunks.isEmpty || hunk >= hunks.count - 1).help(L("Next change"))
                                .accessibilityLabel(L("Next change"))
                            Spacer()
                            Text(model.selected?.area == .staged ? L("Index") : L("Working tree"))
                        }.font(.caption).padding(6)
                        Divider()
                        GeometryReader { geometry in
                            ScrollView([.horizontal, .vertical]) {
                                LazyVStack(spacing: 0) {
                                    ForEach(model.preview.rows) { row in
                                        diffRow(row, width: max(geometry.size.width, 760))
                                            .id(row.id)
                                    }
                                }
                                .frame(minHeight: geometry.size.height, alignment: .topLeading)
                            }
                        }
                    }
                    .onAppear { jump(proxy) }
                    .onChange(of: hunk) { jump(proxy) }
                    .onChange(of: model.selected?.id) { proxy.scrollTo(0, anchor: .top) }
                }
            }
        }
    }
    private func jump(_ proxy: ScrollViewProxy) {
        if hunks.indices.contains(hunk) { proxy.scrollTo(hunks[hunk], anchor: .top) }
    }
    @ViewBuilder private func diffRow(_ row: GitChanges.Row, width: CGFloat) -> some View {
        if row.header {
            Text(row.oldText).font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.secondaryText).padding(.vertical, 4)
                .frame(width: width, alignment: .leading).background(Theme.accent.opacity(0.12))
        } else {
            HStack(alignment: .top, spacing: 0) {
                cell(line: row.oldLine, text: row.oldText, other: row.newText,
                     changed: row.changed, color: Theme.diffRemoved, width: width / 2)
                cell(line: row.newLine, text: row.newText, other: row.oldText,
                     changed: row.changed, color: Theme.diffAdded, width: width / 2)
            }
        }
    }
    private func cell(line: Int?, text: String, other: String, changed: Bool, color: Color, width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Text(line.map(String.init) ?? "").foregroundStyle(Theme.secondaryText).frame(width: 38, alignment: .trailing)
            Text(highlight(text, other: other, changed: changed, color: color))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 2).padding(.trailing, 5)
        .frame(width: width, alignment: .leading)
        .background(changed && line != nil ? color.opacity(0.45) : .clear)
    }
    private func highlight(_ text: String, other: String, changed: Bool, color: Color) -> AttributedString {
        let text = text.replacingOccurrences(of: "\r", with: "␍")
        let other = other.replacingOccurrences(of: "\r", with: "␍")
        guard changed, !text.isEmpty else { return AttributedString(text) }
        let a = Array(text), b = Array(other)
        var prefix = 0, suffix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
        while suffix < min(a.count, b.count) - prefix,
              a[a.count - suffix - 1] == b[b.count - suffix - 1] { suffix += 1 }
        var result = AttributedString(String(a.prefix(prefix)))
        var change = AttributedString(String(a[prefix..<(a.count - suffix)]))
        change.backgroundColor = color.opacity(0.65)
        result += change
        result += AttributedString(String(a.suffix(suffix)))
        return result
    }
}

/// Sheets cannot enter native full screen. Keep the original sheet mounted and
/// share its selection/preview with a temporary, independently sized window.
@MainActor
final class DiffFullscreenController: NSObject, ObservableObject, NSWindowDelegate {
    @Published var hunk = 0
    @Published private(set) var transitioning = false
    private(set) var window: NSWindow?
    weak var sourceWindow: NSWindow?
    private weak var model: ChangesModel?
    private let makeWindow: @MainActor () -> NSWindow

    init(makeWindow: @escaping @MainActor () -> NSWindow = {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                 styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    }) {
        self.makeWindow = makeWindow
        super.init()
    }

    func present(model: ChangesModel) {
        guard model.selected != nil else { return }
        if let window { window.makeKeyAndOrderFront(nil); return }
        self.model = model
        let window = makeWindow()
        self.window = window
        window.isReleasedWhenClosed = false
        window.title = L("Changes")
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentMinSize = NSSize(width: 500, height: 320)
        window.contentView = NSHostingView(rootView: ChangesDiffContent(model: model, fullscreen: self, expanded: true))
        window.delegate = self
        if let screen = sourceWindow?.screen ?? NSScreen.main { window.setFrame(screen.visibleFrame, display: false) }
        transitioning = true
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }

    func restore() {
        guard let window, !transitioning else { return }
        transitioning = true
        window.toggleFullScreen(nil)
    }

    func close() {
        guard let window else { return }
        self.window = nil
        transitioning = false
        window.delegate = nil
        window.close()
        window.contentView = nil
    }

    func windowDidEnterFullScreen(_ notification: Notification) { transitioning = false }
    func windowWillExitFullScreen(_ notification: Notification) { transitioning = true }
    func windowDidExitFullScreen(_ notification: Notification) {
        model?.hunk = hunk
        close()
        if model?.selected != nil { sourceWindow?.makeKeyAndOrderFront(nil) }
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { close() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { transitioning = false }
    func windowWillClose(_ notification: Notification) {
        window = nil
        transitioning = false
    }
}

/// Scope plain arrows to the sheet, including when selectable diff text has
/// focus. SwiftUI arrow shortcuts also match Shift-arrow, which would steal
/// native text selection, so check the actual event modifiers here.
struct DiffFileKeys: NSViewRepresentable {
    let model: ChangesModel
    var active = true
    var fullscreen: DiffFullscreenController? = nil

    final class KeyView: NSView {
        weak var model: ChangesModel?
        weak var fullscreen: DiffFullscreenController?
        var active = true
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            fullscreen?.sourceWindow = window
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) == true ? nil : event }
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        func handle(_ event: NSEvent) -> Bool {
            guard active, let window, event.window === window, event.type == .keyDown,
                  let model, model.selected != nil,
                  !EmbeddedTerminalController.isTerminal(window.firstResponder),
                  !(window.firstResponder is NSTextField), !(window.firstResponder is NSTextView),
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  event.keyCode == 125 || event.keyCode == 126 else { return false }
            model.moveDiff(by: event.keyCode == 125 ? 1 : -1)
            return true
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            handle(event) || super.performKeyEquivalent(with: event)
        }
    }
    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.model = model
        view.active = active
        view.fullscreen = fullscreen
        return view
    }
    func updateNSView(_ view: KeyView, context: Context) {
        view.model = model
        view.active = active
        view.fullscreen = fullscreen
    }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.stop()
        view.model = nil
    }
}
#endif
