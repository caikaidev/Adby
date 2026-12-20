#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Project / worktree selector in the window toolbar. The button opens the
/// worktree overview panel: every checkout with status and its latest commit,
/// one click to switch. No permanent sidebar is needed to switch checkouts.
struct WorktreeMenu: View {
    @EnvironmentObject private var terminals: TerminalWorkspace
    @EnvironmentObject private var model: AdbyModel
    let projectName: String
    let onOpen: (CheckoutContext) -> Void
    let onNew: () -> Void
    let onManage: () -> Void
    let onPrune: () -> Void

    @State private var panelPresented = false

    private var activeContext: CheckoutContext? { terminals.activeContext ?? terminals.primaryContext }

    var body: some View {
        Button { panelPresented.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: activeContext?.isPrimary == false ? "arrow.triangle.branch" : "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(activeContext?.isPrimary == false ? Theme.accent : Theme.secondaryText)
                Text(labelText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(Theme.secondaryText)
            }
            .font(AppFont.callout)
            .frame(maxWidth: 190, alignment: .leading)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(panelPresented ? Theme.selection : Theme.surface,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $panelPresented, arrowEdge: .bottom) {
            WorktreeChooserPanel(
                projectName: projectName,
                onOpen: { context in
                    panelPresented = false
                    onOpen(context)
                },
                onNew: {
                    panelPresented = false
                    onNew()
                },
                onManage: {
                    panelPresented = false
                    onManage()
                },
                onPrune: {
                    panelPresented = false
                    onPrune()
                })
        }
        .help(activeContext?.path ?? projectName)
    }

    private var labelText: String {
        guard let context = activeContext else { return projectName }
        let folder = URL(fileURLWithPath: context.path).lastPathComponent
        return context.displayName == folder ? context.displayName : "\(context.displayName) · \(folder)"
    }
}

/// Worktree overview panel shared by the toolbar button and the terminal menu.
/// Every checkout shows its branch, status and latest commit; clicking a row
/// switches to it, reusing an existing terminal tab when there is one.
/// Keyboard: ↑/↓ move the selection, Return opens it, Esc closes the panel.
struct WorktreeChooserPanel: View {
    @EnvironmentObject private var terminals: TerminalWorkspace
    @EnvironmentObject private var model: AdbyModel
    let projectName: String
    let onOpen: (CheckoutContext) -> Void
    let onNew: () -> Void
    let onManage: () -> Void
    let onPrune: () -> Void

    /// Latest commit title per canonical worktree path.
    @State private var subjects: [String: String] = [:]
    @State private var selectedPath: String?
    @State private var hoveredPath: String?
    @State private var keyboardMonitor: Any?
    @State private var subjectReload = 0

    private var rowList: [GitWorktree] { terminals.worktrees }
    private var fallbackPrimary: CheckoutContext? {
        rowList.isEmpty ? terminals.primaryContext : nil
    }

    private struct RowModel: Identifiable {
        let path: String
        let context: CheckoutContext
        let displayName: String
        let folder: String
        let isMain: Bool
        let invalid: Bool
        let changedCount: Int?
        let device: String
        let running: Bool
        let subject: String?
        var id: String { path }
    }

    private var models: [RowModel] {
        if let primary = fallbackPrimary { return [primaryModel(primary)] }
        return rowList.map(rowModel)
    }
    private var selectable: [RowModel] { models.filter { !$0.invalid } }
    private var currentPath: String? {
        guard let path = (terminals.activeContext ?? terminals.primaryContext)?.path else { return nil }
        return GitWorktrees.canonical(path)
    }
    private var panelHeight: CGFloat {
        min(max(150, 40 + CGFloat(max(models.count, 1)) * 64), 416)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            panelContent
        }
        .frame(width: 380)
        .frame(height: panelHeight)
        .background(Theme.canvas)
        .onAppear {
            installKeyboardMonitor()
            ensureSelection()
        }
        .onDisappear { removeKeyboardMonitor() }
        .task(id: taskID) {
            ensureSelection()
            await loadSubjects()
        }
    }

    private var taskID: String {
        "\(rowList.map(\.path).joined(separator: "\u{1F}"))#\(subjectReload)"
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text(projectName)
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("·").foregroundStyle(Theme.secondaryText)
            Text(L("%@ Worktrees", max(rowList.count, fallbackPrimary == nil ? 0 : 1)))
                .foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 8)
            Button { onNew() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(terminals.primaryContext == nil || !terminals.canAdd)
            .help(L("New Worktree…"))
            Menu {
                Button(L("Refresh Worktrees")) {
                    refreshWorktrees()
                    subjectReload += 1
                }
                Button(L("Prune…")) { onPrune() }
                Button(L("Manage Worktrees…")) { onManage() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11))
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("More worktree actions"))
        }
        .font(AppFont.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: Content

    @ViewBuilder
    private var panelContent: some View {
        if terminals.worktreeLoading && rowList.isEmpty {
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rowList.isEmpty, !terminals.worktreeMessage.isEmpty {
            Text(terminals.worktreeMessage)
                .font(AppFont.caption)
                .foregroundStyle(Theme.secondaryText)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if models.isEmpty {
            Text(L("Choose a Git repository first."))
                .font(AppFont.caption)
                .foregroundStyle(Theme.secondaryText)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(models) { row in
                            rowView(row)
                                .id(row.id)
                        }
                    }
                    .padding(4)
                }
                .onAppear {
                    if let selectedPath { proxy.scrollTo(selectedPath, anchor: .center) }
                }
                .onChange(of: selectedPath) { _, newPath in
                    if let newPath { proxy.scrollTo(newPath, anchor: .center) }
                }
            }
        }
    }

    private func rowView(_ row: RowModel) -> some View {
        let isCurrent = row.path == currentPath
        let isHovered = hoveredPath == row.id
        var statusParts: [String] = [row.folder]
        if let count = row.changedCount, count > 0 { statusParts.append(L("%@ changes", count)) }
        if !row.device.isEmpty { statusParts.append(row.device) }
        if row.running { statusParts.append(L("running")) }
        if row.invalid { statusParts.append(L("unavailable")) }
        return HStack(spacing: 8) {
            Image(systemName: row.isMain ? "folder" : "arrow.triangle.branch")
                .font(.system(size: 11))
                .foregroundStyle(isCurrent ? Theme.accent : (row.isMain ? Theme.secondaryText : Theme.accent))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if isCurrent {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    Text(row.displayName)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if row.isMain, !isCurrent {
                        Text(L("main")).font(AppFont.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
                Text(statusParts.joined(separator: " · "))
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subject = row.subject, !subject.isEmpty {
                    Text(subject)
                        .font(AppFont.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if isHovered {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.context.path)])
                } label: { Image(systemName: "folder").font(.system(size: 11)) }
                    .buttonStyle(.borderless)
                    .help(L("Reveal in Finder"))
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.context.path, forType: .string)
                } label: { Image(systemName: "doc.on.doc").font(.system(size: 11)) }
                    .buttonStyle(.borderless)
                    .help(L("Copy Worktree Path"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(row.invalid ? 0.55 : 1)
        .background(rowBackground(isCurrent: isCurrent, isHovered: isHovered, isSelected: selectedPath == row.id),
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture {
            guard !row.invalid else { return }
            selectedPath = row.id
            onOpen(row.context)
        }
        .onHover { hover in
            hoveredPath = hover ? row.id : (hoveredPath == row.id ? nil : hoveredPath)
        }
        .help(L("Open this worktree in a terminal") + "\n" + row.context.path)
    }

    private func rowBackground(isCurrent: Bool, isHovered: Bool, isSelected: Bool) -> Color {
        if isCurrent { return Theme.accent.opacity(0.15) }
        if isHovered { return Theme.text.opacity(0.05) }
        if isSelected { return Theme.accent.opacity(0.06) }
        return Color.clear
    }

    // MARK: Models

    private func rowModel(_ worktree: GitWorktree) -> RowModel {
        let context = terminals.context(for: worktree, kind: worktree.isMain ? .primary : .linked)
        let canonical = GitWorktrees.canonical(worktree.path) ?? worktree.path
        let sessions = terminals.sessions(in: context)
        return RowModel(
            path: canonical,
            context: context,
            displayName: context.displayName,
            folder: URL(fileURLWithPath: worktree.path).lastPathComponent,
            isMain: worktree.isMain,
            invalid: worktree.isPrunable || terminals.isInvalid(context.path),
            changedCount: terminals.status(for: context.path)?.changedCount,
            device: model.deviceSerial(for: context.path),
            running: sessions.contains { $0.controller.hasRunningJob },
            subject: subjects[canonical])
    }

    private func primaryModel(_ context: CheckoutContext) -> RowModel {
        let canonical = GitWorktrees.canonical(context.path) ?? context.path
        let sessions = terminals.sessions(in: context)
        return RowModel(
            path: canonical,
            context: context,
            displayName: context.displayName,
            folder: URL(fileURLWithPath: context.path).lastPathComponent,
            isMain: true,
            invalid: terminals.isInvalid(context.path),
            changedCount: nil,
            device: model.deviceSerial(for: context.path),
            running: sessions.contains { $0.controller.hasRunningJob },
            subject: nil)
    }

    // MARK: Subjects

    /// One branch listing covers every branch checkout; detached HEADs need
    /// one bounded lookup each.
    private func loadSubjects() async {
        let repository = terminals.repositoryRoot.isEmpty
            ? terminals.primaryContext?.path ?? ""
            : terminals.repositoryRoot
        guard !repository.isEmpty, !rowList.isEmpty else { return }
        let worktrees = rowList
        let branchList = (try? await Task.detached(priority: .userInitiated) {
            try GitWorktrees.branches(repository: repository)
        }.value) ?? []
        var byBranch: [String: String] = [:]
        for branch in branchList {
            guard let subject = branch.subject, !subject.isEmpty else { continue }
            if !branch.isRemote || byBranch[branch.name] == nil { byBranch[branch.name] = subject }
        }
        var map: [String: String] = [:]
        for worktree in worktrees {
            guard let canonical = GitWorktrees.canonical(worktree.path) else { continue }
            if let branch = worktree.branch, let subject = byBranch[branch] {
                map[canonical] = subject
            }
        }
        for worktree in worktrees where worktree.branch == nil {
            guard let head = worktree.head, let canonical = GitWorktrees.canonical(worktree.path) else { continue }
            let subject = await Task.detached(priority: .userInitiated) {
                GitWorktrees.commitSubject(repository: repository, revision: head)
            }.value
            if let subject, !subject.isEmpty {
                map[canonical] = subject
            }
        }
        subjects = map
    }

    private func refreshWorktrees() {
        let repository = terminals.repositoryRoot.isEmpty
            ? terminals.primaryContext?.path
            : terminals.repositoryRoot
        guard let repository, !repository.isEmpty else { return }
        terminals.reloadWorktrees(repository: repository)
    }

    // MARK: Keyboard

    /// Local key monitor while the panel is on screen: arrows move the
    /// selection, Return opens it. Esc closes the popover natively.
    private func installKeyboardMonitor() {
        guard keyboardMonitor == nil else { return }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let key = event.specialKey else { return event }
            switch key {
            case .downArrow:
                moveSelection(1)
                return nil
            case .upArrow:
                moveSelection(-1)
                return nil
            case .carriageReturn:
                openSelected()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyboardMonitor() {
        if let keyboardMonitor {
            NSEvent.removeMonitor(keyboardMonitor)
            self.keyboardMonitor = nil
        }
    }

    private func moveSelection(_ delta: Int) {
        let candidates = selectable
        guard !candidates.isEmpty else { return }
        let index = candidates.firstIndex { $0.id == selectedPath } ?? -1
        let next = min(max(index + delta, 0), candidates.count - 1)
        selectedPath = candidates[next].id
    }

    private func openSelected() {
        guard let selectedPath,
              let row = models.first(where: { $0.id == selectedPath }),
              !row.invalid else { return }
        onOpen(row.context)
    }

    private func ensureSelection() {
        if selectedPath == nil {
            selectedPath = currentPath ?? selectable.first?.id
        }
    }
}

struct WorktreeManagementView: View {
    @EnvironmentObject private var terminals: TerminalWorkspace
    @Environment(\.dismiss) private var dismiss
    let onOpen: (CheckoutContext) -> Void
    let onNew: () -> Void
    let onRemove: (GitWorktree) -> Void
    let onPrune: () -> Void
    let onReveal: (String) -> Void
    let onCopy: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(L("Worktrees")).font(.headline)
                if terminals.worktreeLoading { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("New Worktree…")) { onNew() }
                    .disabled(terminals.primaryContext == nil || !terminals.canAdd)
                Button(L("Refresh")) { reload() }
                Button(L("Prune…")) { onPrune() }
                Button(L("Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            if terminals.worktrees.isEmpty, !terminals.worktreeLoading {
                Text(terminals.worktreeMessage.isEmpty ? L("Choose a Git repository first.") : terminals.worktreeMessage)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(terminals.worktrees) { worktree in
                            row(worktree)
                            Divider()
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(L("Branches are kept when a worktree is removed; only clean, app-managed worktrees with no running terminal can be removed."))
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                Spacer()
            }
            .padding(10)
        }
        .frame(width: 720, height: 460)
        .background(Theme.canvas)
        .onAppear { reload() }
    }

    private func row(_ worktree: GitWorktree) -> some View {
        let context = terminals.context(for: worktree, kind: worktree.isMain ? .primary : .linked)
        let folder = URL(fileURLWithPath: worktree.path).lastPathComponent
        let status = terminals.status(for: context.path)
        let sessions = terminals.sessions(in: context)
        let invalid = terminals.isInvalid(context.path) || worktree.isPrunable
        return HStack(spacing: 10) {
            Image(systemName: worktree.isMain ? "folder" : "arrow.triangle.branch")
                .foregroundStyle(worktree.isMain ? Theme.secondaryText : Theme.accent)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(context.displayName).fontWeight(.medium)
                    if worktree.isMain { Text(L("main")).font(.caption).foregroundStyle(Theme.secondaryText) }
                    if invalid {
                        Label(L("Unavailable"), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                }
                Text(worktree.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(folder).font(.caption).foregroundStyle(Theme.secondaryText)
                    if let count = status?.changedCount {
                        Text(L("%@ changes", count)).font(.caption)
                            .foregroundStyle(count == 0 ? Theme.secondaryText : Theme.warning)
                    }
                    if !sessions.isEmpty {
                        Text(L("%@ terminals", sessions.count)).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            Spacer(minLength: 8)
            Button(L("Terminal")) { onOpen(context); dismiss() }
                .disabled(invalid)
            Button { onReveal(worktree.path) } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless)
                .help(L("Reveal in Finder"))
            Button { onCopy(worktree.path) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help(L("Copy Worktree Path"))
            if !worktree.isMain {
                Button(L("Remove…"), role: .destructive) { onRemove(worktree) }
                    .disabled(invalid || sessions.contains { $0.controller.hasRunningJob })
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func reload() {
        guard let repository = terminals.repositoryRoot.isEmpty
            ? terminals.primaryContext?.path : terminals.repositoryRoot else { return }
        terminals.reloadWorktrees(repository: repository)
    }
}
#endif
