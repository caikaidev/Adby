#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// The add button stays reachable when the strip overflows. Hovering swaps
/// only the close button's opacity, leaving every label and hit target in place.
struct SessionTabStrip: View {
    @EnvironmentObject private var terminals: TerminalWorkspace
    let onClose: (TerminalWorkspace.Session) -> Void
    let onAdd: () -> Void
    @State private var hovered: UUID?

    static let gap: CGFloat = 3
    static let minimumTabWidth: CGFloat = 112

    static func tabWidth(available: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return max(minimumTabWidth, (available - CGFloat(count - 1) * gap) / CGFloat(count))
    }

    var body: some View {
        let path = terminals.activeContext?.path ?? ""
        let visible = terminals.sessions.filter { $0.context.path == path }
        return HStack(spacing: 5) {
            GeometryReader { area in
                let width = Self.tabWidth(available: area.size.width, count: visible.count)
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Self.gap) {
                            ForEach(Array(visible.enumerated()), id: \.element.id) { index, session in
                                tab(session, number: index + 1)
                                    .frame(width: width, height: 28)
                                    .id(session.id)
                            }
                        }
                    }
                    .onAppear { scroll.scrollTo(terminals.selectedID) }
                    .onChange(of: terminals.selectedID) { _, id in scroll.scrollTo(id) }
                    .onChange(of: area.size.width) { scroll.scrollTo(terminals.selectedID) }
                }
            }
            Button(action: onAdd) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    .frame(width: 25, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!terminals.canAdd)
            .help(L("New Terminal"))
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .padding(.vertical, 3)
        .background(Theme.panel)
        .onChange(of: path) { hovered = nil }
    }

    private func tab(_ session: TerminalWorkspace.Session, number: Int) -> some View {
        let selected = session.id == terminals.selectedID
        let over = hovered == session.id
        let title = terminals.customTitles[session.id] ?? session.controller.title
        let label = title.isEmpty ? L("Terminal") : title
        return ZStack(alignment: .trailing) {
            Button { terminals.select(session.id) } label: {
                HStack(spacing: 3) {
                    Text("\(number)").monospacedDigit().frame(width: 22)
                        .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
                    Text(label).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity)
                    Color.clear.frame(width: 22)
                }
                .padding(.horizontal, 3)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(label + "\n" + session.controller.currentDirectory)
            if terminals.sessions.count > 1 {
                Button { onClose(session) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(L("Close Terminal"))
                .accessibilityLabel(L("Close Terminal") + " \(number) " + label)
                .opacity(over ? 1 : 0)
                .allowsHitTesting(over)
                .padding(.trailing, 3)
            }
        }
        .font(AppFont.caption)
        .background(selected ? Theme.surface : (over ? Theme.selection.opacity(0.5) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottom) {
            if selected { Capsule().fill(Theme.accent).frame(height: 2).padding(.horizontal, 6) }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = session.id }
            else if hovered == session.id { hovered = nil }
        }
        .contextMenu {
            Button(L("Rename terminal")) { rename(session) }
            Button(L("Close Terminal")) { onClose(session) }.disabled(terminals.sessions.count <= 1)
        }
    }

    private func rename(_ session: TerminalWorkspace.Session) {
        let alert = NSAlert()
        alert.messageText = L("Rename terminal")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = terminals.customTitles[session.id] ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: L("OK"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            terminals.customTitles[session.id] = name.isEmpty ? nil : name
        }
    }
}

/// The view bar owns the three content layouts and the terminal's own actions
/// that used to consume a full header row.
struct WorkspaceViewBar: View {
    @EnvironmentObject private var model: AdbyModel
    @EnvironmentObject private var terminals: TerminalWorkspace
    @ObservedObject var layout: WorkspacePreferences
    let changeCount: Int
    let onNewTerminal: () -> Void
    let onNewWorktree: () -> Void
    let onManageWorktrees: () -> Void
    let onOpenWorktree: (CheckoutContext) -> Void
    let onPruneWorktrees: () -> Void
    let perform: (WorkbenchAction) -> Void

    @State private var worktreeSwitcherVisible = false

    private var terminal: EmbeddedTerminalController { terminals.active }

    private var isStale: Bool {
        guard let context = terminals.context(for: terminal) else { return terminal.hasStarted }
        let launched = GitWorktrees.canonical(terminal.launchedProject)
        let bound = GitWorktrees.canonical(context.path)
        return terminal.hasStarted && (terminal.launchedSerial != model.deviceSerial(for: context.path)
            || (launched != nil && bound != nil && launched != bound)
            || terminal.launchedBuiltinPrompt != terminal.preferredBuiltinPrompt)
    }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 4) {
                modeButton(.terminal, systemImage: "terminal")
                modeButton(.changes, systemImage: "arrow.triangle.branch", badge: changeCount)
                ForEach([WorkbenchAction.agent, .history, .verify, .source, .tools]) { action in
                    Button { perform(action) } label: {
                        Image(systemName: action.symbol).frame(width: 23, height: 22)
                    }.buttonStyle(.borderless).help(action.title).accessibilityLabel(action.title)
                }
                Spacer(minLength: 6)
                if layout.mode == .split && geo.size.width < WorkspaceFrames.minimumSplitContentWidth {
                    Text(L("Widen the window to view both"))
                        .font(AppFont.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .fixedSize()
                }
                if terminals.shellFreeContext == nil && isStale {
                    Button { restart() } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.warning)
                    }
                    .buttonStyle(.borderless)
                    .help(L("Device, project or prompt settings changed: restart this terminal to use the current settings"))
                }
                if geo.size.width > 610 { editorButton(width: geo.size.width) }
                terminalMenu
                mirrorToggle
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
        }
        .frame(height: 32)
        .background(Theme.panel)
    }

    /// Changes is the side-by-side view, not a full-screen page: the diff sits
    /// beside the terminal and a narrow window falls back to the exclusive diff.
    private func modeButton(_ mode: WorkspaceViewMode, systemImage: String, badge: Int = 0) -> some View {
        let selected = mode == .terminal ? layout.mode == .terminal : layout.mode != .terminal
        return Button {
            if mode == .terminal {
                layout.mode = .terminal
                if terminals.shellFreeContext == nil { terminals.showPane(.shell(terminals.selectedID)) }
                else if terminals.canAdd { onNewTerminal() }
            } else if layout.mode == .terminal { layout.showChanges() } else { layout.mode = .terminal }
            if case .shell = terminals.arrangement.focus { terminal.focus() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 10))
                Text(mode.title)
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 4)
                        .background(Theme.separator, in: Capsule())
                }
            }
            .font(AppFont.caption)
            .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(selected ? Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .semanticControl(mode == .changes ? ControlID.changesToggle : nil, role: .button, label: mode.title)
        .help(mode.title)
    }

    /// Obvious entry point for the folder the active terminal is bound to.
    /// Without a title it degrades to the icon so narrow windows keep their
    /// layout; an unavailable editor keeps the slot but disables it.
    private func editorButton(width: CGFloat) -> some View {
        let directory = EditorTarget.directory(activeCheckout: terminals.activeContext?.path,
                                               projectRoot: model.projectPath)
        let available = EditorLauncher.canOpenInVSCode && !directory.isEmpty
        let showsTitle = width >= 560
        return Button { EditorLauncher.openInVSCode(directory) } label: {
            HStack(spacing: 5) {
                editorIcon
                if showsTitle { Text(L("VS Code")).font(AppFont.caption) }
            }
            .foregroundStyle(available ? Theme.text : Theme.secondaryText)
            .padding(.horizontal, showsTitle ? 8 : 5)
            .frame(height: 24)
            .background(available ? Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .help(available ? L("Open %@ in VS Code", directory) : L("VS Code is not installed."))
    }

    @ViewBuilder private var editorIcon: some View {
        if let icon = EditorLauncher.vscodeIcon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 13, height: 13)
        } else {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 11))
                .frame(width: 13, height: 13)
        }
    }

    private var mirrorToggle: some View {
        Button {
            if model.mirrorVisible {
                Task { await model.hideMirrorPane() }
            } else {
                model.showMirrorPane()
            }
        } label: {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 12))
                .foregroundStyle(model.mirrorVisible ? Theme.accent : Theme.secondaryText)
                .frame(width: 24, height: 24)
                .background(model.mirrorVisible ? Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(model.mirrorVisible ? L("Hide Mirror")
              : L("Show the device screen in a column on the right; click, drag, scroll and type to control it"))
    }

    private var terminalMenu: some View {
        Menu {
            Button(L("Restart Terminal")) { restart() }.disabled(terminals.shellFreeContext != nil || terminal.hasRunningJob)
            Button(L("cd Worktree Root")) { changeToWorktreeRoot() }
                .disabled(terminals.shellFreeContext != nil || !terminal.isRunning || terminals.context(for: terminal) == nil)
            Button(L("New Terminal")) { onNewTerminal() }
                .disabled(!terminals.canAdd)
            Button(L("New Worktree…")) { onNewWorktree() }
                .disabled(terminals.primaryContext == nil)
            Button(L("Switch Worktree…")) { worktreeSwitcherVisible = true }
                .disabled(terminals.worktrees.isEmpty && terminals.primaryContext == nil)
            Divider()
            if let context = terminals.activeContext {
                Button(L("Reveal in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: context.path)])
                }
                Button(L("Copy Worktree Path")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(context.path, forType: .string)
                }
            }
            Button(L("Manage Worktrees…")) { onManageWorktrees() }
            Divider()
            Menu(L("Terminal Settings")) {
                TerminalSettingsMenuItems(controller: terminal)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12))
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Terminal actions and settings"))
        .popover(isPresented: $worktreeSwitcherVisible, arrowEdge: .bottom) {
            WorktreeChooserPanel(
                projectName: switcherProjectName,
                onOpen: { context in
                    worktreeSwitcherVisible = false
                    onOpenWorktree(context)
                },
                onNew: {
                    worktreeSwitcherVisible = false
                    onNewWorktree()
                },
                onManage: {
                    worktreeSwitcherVisible = false
                    onManageWorktrees()
                },
                onPrune: {
                    worktreeSwitcherVisible = false
                    onPruneWorktrees()
                })
        }
    }

    private var switcherProjectName: String {
        terminals.primaryContext.map { URL(fileURLWithPath: $0.path).lastPathComponent }
            ?? URL(fileURLWithPath: model.projectPath).lastPathComponent
    }

    private func restart() {
        guard let context = terminals.context(for: terminal), terminals.shellFreeContext == nil else { return }
        if terminal.hasRunningJob {
            let alert = NSAlert()
            alert.messageText = L("Close terminal with a running task?")
            alert.informativeText = L("Closing this terminal will end its shell and may interrupt the running agent or command.")
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: L("Restart Terminal"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        terminal.start(directory: context.path,
                       environment: model.terminalEnvironment(for: context),
                       serial: model.deviceSerial(for: context.path))
    }

    private func changeToWorktreeRoot() {
        guard let context = terminals.context(for: terminal) else { return }
        terminal.changeDirectory(to: context.path)
    }
}

/// One-line build feedback. The bar only exists while a task runs or after the
/// most recent task finished; its target is the snapshot taken at launch.
struct TaskResultBar: View {
    @EnvironmentObject private var model: AdbyModel
    @Binding var expanded: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let task = model.activeTask {
                ProgressView().controlSize(.small).scaleEffect(0.65).frame(width: 14, height: 14)
                Text(L("Running %@", task.actionTitle)).lineLimit(1)
                Text("·").foregroundStyle(Theme.secondaryText)
                Text(L("%@ → %@", task.branch, task.deviceName)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                Spacer(minLength: 0)
                Button(L("Stop")) { model.cancelAction() }
                    .buttonStyle(.borderless)
            } else if let result = model.lastTaskResult {
                Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(result.succeeded ? Theme.success : Theme.warning)
                    .font(.system(size: 11))
                Text(result.actionTitle).lineLimit(1)
                Text("·").foregroundStyle(Theme.secondaryText)
                Text(L("%@ → %@", result.branch, result.deviceName)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                Text("·").foregroundStyle(Theme.secondaryText)
                Text(result.succeeded ? L("Succeeded") : L("Failed"))
                    .foregroundStyle(result.succeeded ? Theme.success : Theme.warning)
                Text(result.elapsed).foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 0)
                Button(expanded ? L("Hide Output") : L("View Output")) { expanded.toggle() }
                    .buttonStyle(.borderless)
                Button { onDismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help(L("Dismiss task result"))
            }
        }
        .font(AppFont.caption)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Theme.panel)
        .help(taskHelp)
    }

    private var taskHelp: String {
        if let task = model.activeTask {
            return L("Worktree %@\nDirectory %@\nDevice %@", task.root, task.directory, task.deviceSerial)
        }
        if let result = model.lastTaskResult {
            return L("Worktree %@\nDirectory %@\nDevice %@\n%@", result.root, result.directory, result.deviceSerial, result.exitDescription)
        }
        return ""
    }
}
#endif
