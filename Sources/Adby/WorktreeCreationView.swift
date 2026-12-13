#if os(macOS)
import SwiftUI
import AppKit
import AdbyCore

/// Creates a linked worktree and reports the checkout that a new tab should
/// open. A worktree can check out an existing local branch or start a new
/// branch from a chosen base. The sheet never deletes anything; closing a tab
/// keeps the worktree.
struct WorktreeCreationView: View {
    let projectPath: String
    var initialRevision: String? = nil
    @State private var taskName = ""
    @FocusState private var titleFocused: Bool
    let onCreated: (CheckoutContext) -> Void

    @EnvironmentObject private var terminals: TerminalWorkspace
    @Environment(\.dismiss) private var dismiss

    private enum BranchMode: String, CaseIterable, Identifiable {
        case create, existing
        var id: String { rawValue }
    }

    @State private var mode: BranchMode = .create
    @State private var branch = ""
    @State private var existingBranch = ""
    @State private var base = "HEAD"
    /// Base the sheet picked automatically; a user choice resets ownership.
    @State private var autoPickedBase: String?
    @State private var baseFilter = ""
    @State private var branchFilter = ""
    @State private var branches: [GitBranch] = []
    @State private var loadingBranches = true
    @State private var copyCandidates: [String] = []
    @State private var selectedCopy: Set<String> = []
    @State private var loadingCandidates = true
    @State private var creating = false
    @State private var errorMessage: String?
    @State private var fetchMessage: String?
    /// Prefix (up to and including the last "/") of the last created branch,
    /// so the next sheet starts pre-filled with the habit (e.g. "feature/").
    @AppStorage("adby.worktree.branchPrefix") private var branchPrefix = ""

    private var trimmedBranch: String { branch.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var chosenBranch: String {
        mode == .create ? trimmedBranch : existingBranch
    }
    private var selectedExisting: GitBranch? {
        branches.first { $0.name == existingBranch && !$0.isRemote }
    }
    private var location: String {
        GitWorktrees.proposedPath(repository: projectPath,
                                  branch: chosenBranch.isEmpty ? "worktree" : chosenBranch)
    }
    private var canCreate: Bool {
        guard !creating, !chosenBranch.isEmpty else { return false }
        guard mode == .create else { return selectedExisting?.canCheckOut == true }
        return !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var baseChoices: [(String, String)] {
        var choices: [(String, String)] = [("HEAD", "HEAD")]
        var seen: Set<String> = ["HEAD"]
        // Remote branches first: a new branch usually starts from a remote
        // release branch, so they stay at the top of the base picker.
        for branch in branches where branch.isRemote && seen.insert(branch.name).inserted {
            choices.append((branch.name, branch.name))
        }
        for branch in branches where !branch.isRemote && seen.insert(branch.name).inserted {
            choices.append((branch.name, branch.name))
        }
        if seen.insert(base).inserted {
            choices.append((base, base))
        }
        return choices
    }
    private var localBranches: [GitBranch] { branches.filter { !$0.isRemote } }
    private var trimmedBranchFilter: String {
        branchFilter.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var visibleBranches: [GitBranch] {
        guard !trimmedBranchFilter.isEmpty else { return localBranches }
        return localBranches.filter { $0.name.localizedCaseInsensitiveContains(trimmedBranchFilter) }
    }
    private var showsBranchFilter: Bool { localBranches.count > 12 }
    private var trimmedBaseFilter: String {
        baseFilter.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var showsBaseFilter: Bool { baseChoices.count > 12 }
    private var baseRows: [BranchChooserList.Row] {
        let choices = trimmedBaseFilter.isEmpty
            ? baseChoices
            : baseChoices.filter { $0.1.localizedCaseInsensitiveContains(trimmedBaseFilter) }
        return choices.map { BranchChooserList.Row(id: $0.1, label: $0.0, enabled: true) }
    }
    private var existingRows: [BranchChooserList.Row] {
        visibleBranches.map { branch in
            BranchChooserList.Row(id: branch.name, label: branchLabel(branch),
                                  enabled: branch.canCheckOut)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("New task")).font(.title2.bold())
            TextField(L("Task title (optional)"), text: $taskName)
                .textFieldStyle(.roundedBorder).focused($titleFocused)
                .onChange(of: taskName) { previous, value in
                    let prefix = branchPrefix.isEmpty ? "task/" : branchPrefix
                    if branch.isEmpty || branch == branchPrefix || branch == prefix + WorkspaceNaming.slug(previous) {
                        branch = prefix + WorkspaceNaming.slug(value)
                    }
                }
                .onAppear { titleFocused = true }
            Text(L("Each worktree is an independent checkout of this repository. A new terminal tab opens in it; other tabs keep their own worktree."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L("Branch Source")).gridColumnAlignment(.trailing)
                    Picker(L("Branch Source"), selection: $mode) {
                        Text(L("New Branch")).tag(BranchMode.create)
                        Text(L("Existing Branch")).tag(BranchMode.existing)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 320)
                }
                if mode == .create {
                    GridRow {
                        Text(L("Branch")).gridColumnAlignment(.trailing)
                        TextField(L("Branch name"), text: $branch)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 320)
                    }
                    GridRow {
                        Text(L("Base")).gridColumnAlignment(.trailing)
                        VStack(alignment: .leading, spacing: 6) {
                            if showsBaseFilter {
                                TextField(L("Search branches"), text: $baseFilter)
                                    .textFieldStyle(.roundedBorder)
                            }
                            basePicker
                        }
                    }
                } else {
                    GridRow {
                        Text(L("Branch")).gridColumnAlignment(.trailing)
                        VStack(alignment: .leading, spacing: 6) {
                            if showsBranchFilter {
                                TextField(L("Search branches"), text: $branchFilter)
                                    .textFieldStyle(.roundedBorder)
                            }
                            existingBranchPicker
                        }
                    }
                    if let selectedExisting, let path = selectedExisting.worktreePath {
                        GridRow {
                            Text("").gridColumnAlignment(.trailing)
                            Text(L("Branch %@ is already checked out at %@.", selectedExisting.name,
                                   URL(fileURLWithPath: path).lastPathComponent))
                                .font(.caption)
                                .foregroundStyle(Theme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(width: 320, alignment: .leading)
                        }
                    }
                }
                GridRow {
                    Text(L("Location")).gridColumnAlignment(.trailing)
                    Text(location)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(location)
                }
            }

            GroupBox(L("Local Files")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("These files are ignored by Git, so a new worktree starts without them. Selected files are copied from the current checkout."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if loadingCandidates {
                        ProgressView().controlSize(.small)
                    } else if copyCandidates.isEmpty {
                        Text(L("No ignored top-level files were found."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(copyCandidates, id: \.self) { name in
                            Toggle(name, isOn: Binding(
                                get: { selectedCopy.contains(name) },
                                set: { selected in
                                    if selected { selectedCopy.insert(name) } else { selectedCopy.remove(name) }
                                }))
                                .font(.caption)
                        }
                    }
                    Text(L("Build output is not copied. The first build in a new worktree will take longer."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if let fetchMessage {
                Text(L("Fetching remote branches failed: %@", fetchMessage))
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(creating)
                Button(creating ? L("Creating…") : L("Create Worktree")) { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(creating)
        .task {
            let context = terminals.activeContext
            let initialBase = initialRevision ?? context?.branch ?? context?.head ?? "HEAD"
            base = initialBase
            if branch.isEmpty, !branchPrefix.isEmpty { branch = branchPrefix }
            let repository = projectPath
            // The fetch runs beside the local reads so the sheet stays snappy;
            // its only job is making the remote bases fresh before the user
            // commits to one.
            async let fetchFailure = Task.detached(priority: .userInitiated) { () -> String? in
                do { try GitWorktrees.fetch(repository: repository); return nil }
                catch { return error.localizedDescription }
            }.value
            async let loadedBranches = Task.detached(priority: .userInitiated) {
                (try? GitWorktrees.branches(repository: repository)) ?? []
            }.value
            async let candidates = Task.detached(priority: .userInitiated) {
                GitWorktrees.localCopyCandidates(repository: repository)
            }.value
            let (branchList, names) = await (loadedBranches, candidates)
            branches = branchList
            loadingBranches = false
            if existingBranch.isEmpty {
                existingBranch = branchList.first(where: { $0.canCheckOut })?.name
                    ?? branchList.first(where: { !$0.isRemote })?.name ?? ""
            }
            // A new branch usually starts from the newest remote release
            // branch; a base the user already picked while loading wins.
            if initialRevision == nil, base == initialBase, let release = GitWorktrees.latestReleaseBranch(in: branchList) {
                base = release.name
                autoPickedBase = release.name
            }
            copyCandidates = names
            selectedCopy = Set(names)
            loadingCandidates = false
            // The fetch has settled: refresh the branch list so remote bases
            // are current, but only move a base the sheet still owns.
            if let failure = await fetchFailure {
                fetchMessage = failure
            } else {
                let fresh = await Task.detached(priority: .userInitiated) {
                    (try? GitWorktrees.branches(repository: repository)) ?? []
                }.value
                branches = fresh
                let untouched = base == initialBase
                    || autoPickedBase.map { base == $0 } == true
                if initialRevision == nil, untouched, let release = GitWorktrees.latestReleaseBranch(in: fresh) {
                    base = release.name
                    autoPickedBase = release.name
                }
            }
        }
    }

    @ViewBuilder
    private var basePicker: some View {
        if loadingBranches {
            ProgressView().controlSize(.small).frame(width: 320, alignment: .leading)
        } else if showsBaseFilter {
            if baseRows.isEmpty {
                Text(L("No branch matches “%@”.", baseFilter))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 320, alignment: .leading)
            } else {
                BranchChooserList(rows: baseRows, query: trimmedBaseFilter,
                                  selection: base) { base = $0 }
            }
        } else {
            Picker(L("Base revision"), selection: $base) {
                ForEach(baseChoices, id: \.1) { Text($0.0).tag($0.1) }
            }
            .labelsHidden()
            .frame(width: 320)
        }
    }

    @ViewBuilder
    private var existingBranchPicker: some View {
        if loadingBranches {
            ProgressView().controlSize(.small).frame(width: 320, alignment: .leading)
        } else if localBranches.isEmpty {
            Text(L("This repository has no local branches yet. Create a new branch instead."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320, alignment: .leading)
        } else if showsBranchFilter {
            if existingRows.isEmpty {
                Text(L("No branch matches “%@”.", branchFilter))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 320, alignment: .leading)
            } else {
                BranchChooserList(rows: existingRows, query: trimmedBranchFilter,
                                  selection: existingBranch) { existingBranch = $0 }
            }
        } else {
            Picker(L("Existing Branch"), selection: $existingBranch) {
                ForEach(localBranches) { item in
                    Text(branchLabel(item)).tag(item.name)
                }
            }
            .labelsHidden()
            .frame(width: 320)
        }
    }

    private func branchLabel(_ item: GitBranch) -> String {
        guard let worktreePath = item.worktreePath else { return item.name }
        let folder = URL(fileURLWithPath: worktreePath).lastPathComponent
        return item.name + " · " + L("checked out at %@", folder)
    }

    private func create() {
        creating = true
        errorMessage = nil
        let branch = chosenBranch
        let createBranch = mode == .create
        let base = createBranch ? base : branch
        let copy = Array(selectedCopy)
        Task { @MainActor in
            do {
                let context = try await terminals.createWorktree(
                    branch: branch, base: base, createBranch: createBranch, copyFiles: copy)
                if createBranch {
                    // Remember the namespace habit ("feature/", "bugfix/") so
                    // the next sheet starts with it typed already.
                    if let slash = branch.lastIndex(of: "/") {
                        branchPrefix = String(branch[...slash])
                    } else {
                        branchPrefix = ""
                    }
                }
                creating = false
                if !taskName.isEmpty { WorkspaceMetadata.setName(taskName, for: context.path) }
                onCreated(context)
                dismiss()
            } catch let failure {
                creating = false
                errorMessage = failure.localizedDescription
            }
        }
    }
}

/// Scrollable chooser shown where a repository has many branches: results stay
/// visible in place instead of folding into a popup, and matched substrings
/// are emphasized so the filter is readable at a glance.
private struct BranchChooserList: View {
    struct Row: Identifiable {
        let id: String
        let label: String
        let enabled: Bool
    }

    let rows: [Row]
    let query: String
    let selection: String
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    BranchChooserRow(row: row, query: query,
                                     isSelected: selection == row.id) {
                        onSelect(row.id)
                    }
                }
            }
            .padding(3)
        }
        .frame(width: 320, height: min(180, 10 + CGFloat(rows.count) * 24))
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.separator))
    }
}

private struct BranchChooserRow: View {
    let row: BranchChooserList.Row
    let query: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HighlightedText(text: row.label, query: query)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .foregroundStyle(Theme.text)
        .opacity(row.enabled ? 1 : 0.55)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 4)
            .fill(isSelected ? Theme.accent.opacity(0.18) : Color.clear))
        .contentShape(RoundedRectangle(cornerRadius: 4))
        .onTapGesture { if row.enabled { action() } }
    }
}

/// Single-line text with every case-insensitive occurrence of `query` in the
/// accent color and bold, so a match stands out inside long branch names.
private struct HighlightedText: View {
    let text: String
    let query: String

    var body: Text { highlighted }

    private var highlighted: Text {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !text.isEmpty else { return Text(verbatim: text) }
        var result = Text(verbatim: "")
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text.range(of: query, options: [.caseInsensitive],
                                     range: cursor..<text.endIndex) {
            if cursor < range.lowerBound {
                result = result + Text(verbatim: String(text[cursor..<range.lowerBound]))
            }
            result = result + Text(verbatim: String(text[range]))
                .fontWeight(.bold)
                .foregroundColor(Theme.accent)
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            result = result + Text(verbatim: String(text[cursor..<text.endIndex]))
        }
        return result
    }
}
#endif
