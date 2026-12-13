#if os(macOS)
import SwiftUI
import AdbyCore
import AppKit

/// macOS text styles, each 2 pt larger than the system default.
enum AppFont {
    static let body = Font.system(size: 15)
    static let headline = Font.system(size: 15, weight: .semibold)
    static let callout = Font.system(size: 14)
    static let caption = Font.system(size: 12)
    static let title2 = Font.system(size: 19)
    static let mono = Font.system(size: 13, design: .monospaced)
}

struct AdbyView: View {
    @EnvironmentObject private var model: AdbyModel
    @EnvironmentObject private var terminals: TerminalWorkspace
    private var terminal: EmbeddedTerminalController { terminals.active }
    @EnvironmentObject private var language: LanguageSettings
    @State private var drawerExpanded = false
    @State private var imageImportRequest: ImageImportRequest?
    @State private var worktreeCreation: WorktreeCreationRequest?
    @StateObject private var changes = ChangesModel()
    @EnvironmentObject private var layout: WorkspacePreferences
    @EnvironmentObject private var panels: WorkspacePanels
    @EnvironmentObject private var agents: AgentSessionStore
    @AppStorage("adby.sidebar") private var sidebar = true
    @State private var palette = false
    @State private var tools = false
    @State private var manageWorktrees = false
    @AppStorage("adby.appearance") private var appearance = "system"
    @Environment(\.openWindow) private var openWindow

    /// The language id sits on the content, inside a stable container, so
    /// switching languages rebuilds the strings without re-running onAppear.
    private var sheets: some View {
        ZStack { content.id(language.language) }
        .sheet(item: $model.lastScreenshot) { shot in
            ScreenshotPreview(shot: shot, model: model)
        }
        .sheet(item: $imageImportRequest) { request in
            ImageResourceImportView(choices: request.choices)
        }
        .background(workbenchCommands)
        .sheet(isPresented: $tools) { ToolchainView() }
        .onReceive(NotificationCenter.default.publisher(for: .adbyBranch)) { note in
            worktreeCreation = WorktreeCreationRequest(revision: note.object as? String)
        }
        .onReceive(NotificationCenter.default.publisher(for: .adbyDraft)) { note in
            guard let draft = note.object as? String, let path = terminals.activeContext?.path else { return }
            perform(.agent)
            guard let agent = agents.open(path) else { return }
            if agent.projectPath != path { agent.attach(projectPath: path) }
            agent.promptText += (agent.promptText.isEmpty ? "" : "\n") + draft
        }
        .onReceive(NotificationCenter.default.publisher(for: .adbyLocate)) { note in
            guard let query = note.object as? String else { return }
            SourceBrowser.shared.query = query
            SourceBrowser.shared.show()
        }
        .sheet(item: $worktreeCreation) { request in
            WorktreeCreationView(projectPath: terminals.repositoryRoot.isEmpty
                ? model.projectPath : terminals.repositoryRoot, initialRevision: request.revision) { context in
                openWorktree(context)
            }
        }
        .sheet(isPresented: $manageWorktrees) {
            WorktreeManagementView(
                onOpen: { openWorktree($0) },
                onNew: { worktreeCreation = WorktreeCreationRequest() },
                onRemove: { removeWorktree($0) },
                onPrune: { pruneWorktrees() },
                onReveal: { path in
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                },
                onCopy: { path in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(path, forType: .string)
                })
        }
        .sheet(isPresented: Binding(
            get: { changes.hookReview?.isPresented == true },
            set: { if !$0 { changes.hookReview?.isPresented = false } }
        )) {
            if let session = changes.hookReview { HookReviewSheet(session: session) }
        }
    }

    private var projectBindings: some View {
        sheets
        .onChange(of: model.projectPath) {
            imageImportRequest = nil
            layout.load(projectPath: model.projectPath)
            terminals.configure(projectPath: model.projectPath)
            reconcileTerminalsAfterProjectChange()
        }
        .onChange(of: language.language) { _ in model.languageDidChange() }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
            model.refreshProcesses()
        }
        .onReceive(Timer.publish(every: 8, on: .main, in: .common).autoconnect()) { _ in
            // Cheap `git worktree list` so worktrees created outside Adby
            // (for example with the wtn shell helper) appear on their own.
            terminals.reloadWorktrees(repository: terminals.repositoryRoot.isEmpty
                ? model.projectPath : terminals.repositoryRoot, showsLoading: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .adbyOpenNewWorktree)) { _ in
            guard worktreeCreation == nil,
                  terminals.primaryContext != nil else { return }
            worktreeCreation = WorktreeCreationRequest()
        }
        .onAppear { Theme.applyAppearance(appearance) }
        .onAppear {
            layout.load(projectPath: model.projectPath)
            terminals.configure(projectPath: model.projectPath)
            terminals.startSession = { controller, context in
                controller.start(directory: context.path,
                                 environment: model.terminalEnvironment(for: context),
                                 serial: model.deviceSerial(for: context.path))
            }
            model.activeCheckoutProvider = { [weak terminals] in terminals?.activeContext }
            configureChanges()
            configureSearch()
        }
    }

    var body: some View {
        projectBindings
        .onChange(of: sourceRoots) {
            configureChanges()
            configureSearch()
        }
        .onChange(of: model.deviceBindingChange) { change in
            if let change { updateTerminalDeviceBinding(change) }
        }
        .onChange(of: layout.mode) { layoutModeChanged() }
        .onChange(of: terminals.selectedID) {
            terminal.refreshCurrentDirectory()
            configureChanges()
            configureSearch()
            if layout.mode != .changes { focusShell() }
        }
        .onChange(of: terminals.activeContext?.path) {
            layout.load(projectPath: terminals.activeContext?.path ?? model.projectPath)
            configureChanges()
            configureSearch()
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if terminals.shellFreeContext == nil && layout.mode != .changes { terminal.refreshCurrentDirectory() }
        }
        .onChange(of: panels.logcatVisible) { if !panels.logcatVisible { focusShell() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if layout.mode != .terminal { changes.refresh() }
        }
        .onDisappear { changes.configure(roots: sourceRoots, active: false) }
        .onChange(of: appearance) { Theme.applyAppearance($0) }
        .onChange(of: model.runningActionID) { id in
            if id != nil { drawerExpanded = true }
        }
    }

    private var content: some View {
        Group {
            if #available(macOS 26.0, *) {
                mainArea
                    .safeAreaBar(edge: .top, spacing: 0) { toolbar }
                    .safeAreaBar(edge: .bottom, spacing: 0) { statusBar }
            } else {
                VStack(spacing: 0) {
                    toolbar
                    Divider()
                    mainArea
                    Divider()
                    statusBar
                }
            }
        }
        .font(AppFont.body)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .background(Theme.canvas)
        .background(WindowThemer())
    }

    private var mainArea: some View {
        HStack(spacing: 0) {
            activityRail
            Divider()
            if sidebar {
                WorkspaceSidebar(open: openWorktree, newTask: { perform(.task) }, manage: { manageWorktrees = true })
                Divider()
            }
            workspaceContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) { screenshotToast }
    }

    private var activityRail: some View {
        VStack(spacing: 16) {
            Button { sidebar.toggle() } label: { Image(systemName: "sidebar.leading") }
                .buttonStyle(.borderless).help(L("Workspaces"))
            Button { palette.toggle() } label: { Image(systemName: "command") }
                .buttonStyle(.borderless).help(L("Find an action or workspace"))
                .popover(isPresented: $palette, arrowEdge: .trailing) {
                    WorkbenchPalette(perform: perform, open: openWorktree)
                }
            iconButton("list.bullet.rectangle", active: panels.logcatVisible, help: L("Show Logcat"),
                       id: ControlID.logcatToggle) { panels.logcatVisible.toggle() }
                .accessibilityLabel(L("Show Logcat"))
            iconButton("iphone.gen3", active: model.mirrorVisible, help: L("Mirror"),
                       id: ControlID.mirrorToggle) { model.toggleMirrorPane() }
                .accessibilityLabel(L("Mirror"))
            iconButton("photo.badge.plus", help: L("Import Image Resource"),
                       id: ControlID.importImage) { presentImageImport() }
                .accessibilityLabel(L("Import Image Resource"))
                .disabled(model.projectPath.isEmpty)
            Spacer()
            Menu {
                Toggle(L("Show Logcat"), isOn: $panels.logcatVisible)
                Toggle(L("Mirror"), isOn: Binding(get: { model.mirrorVisible }, set: { _ in model.toggleMirrorPane() }))
                Picker(L("Logcat Position"), selection: $panels.logcatDock) {
                    ForEach(LogcatDock.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
                Divider()
                Text(L("Hiding Logcat does not stop capture."))
            } label: { Image(systemName: "rectangle.3.group") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .semanticControl(ControlID.workspaceLayout, role: .menu, label: L("Workspace Layout"))
                .help(L("Workspace Layout")).accessibilityLabel(L("Workspace Layout"))
        }
        .padding(.vertical, 12).frame(width: 44).background(Theme.panel)
    }

    /// The view bar spans the whole content area, so it stays visible while the
    /// terminal pane itself is hidden by the Changes view.
    private var workspaceContent: some View {
        BottomDrawer(isExpanded: $drawerExpanded, showHeader: model.hasTaskFeedback) {
            workspaceBody
        } header: {
            TaskResultBar(expanded: $drawerExpanded) { model.clearTaskResult() }
        } drawer: {
            consoleOutput
        }
        .onChange(of: drawerExpanded) { expanded in
            if !expanded { focusShell() }
        }
        .onChange(of: model.hasTaskFeedback) { hasFeedback in
            if !hasFeedback {
                drawerExpanded = false
                focusShell()
            }
        }
    }

    private var workspaceBody: some View {
        VStack(spacing: 0) {
            WorkspaceViewBar(
                layout: layout,
                changeCount: changes.changeCount,
                onNewTerminal: { addTerminal() },
                onNewWorktree: { worktreeCreation = WorktreeCreationRequest() },
                onManageWorktrees: { manageWorktrees = true },
                onOpenWorktree: { openWorktree($0) },
                onPruneWorktrees: { pruneWorktrees() }, perform: perform)
            Divider()
            workspacePanes
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var workspacePanes: some View {
        WorkspacePanes(mode: layout.mode, fallbackMode: layout.lastExclusive,
                       showLogcat: panels.logcatVisible,
                       dock: LogcatDock(rawValue: panels.logcatDock) ?? .bottom,
                       showMirror: model.mirrorVisible, inspecting: model.isInspecting,
                       splitRatio: $layout.splitRatio,
                       terminal: terminalColumn,
                       changes: ChangesPanel(
                        model: changes,
                        mode: layout.mode == .split ? .diffOnly : .listAndDiff,
                        visible: layout.mode != .terminal,
                        checkoutName: terminals.activeContext?.displayName ?? "",
                        changesListWidth: $layout.changesListWidth,
                        onExitTerminal: { layout.mode = .terminal; focusShell() },
                        onNewWorktree: { worktreeCreation = WorktreeCreationRequest() }),
                       logs: LogcatPanel()) { frames in
            MirrorPane(session: model.mirror, inspector: model.inspector, frames: frames,
                       onShowChanges: { layout.showChanges() })
        }
    }

    private func layoutModeChanged() {
        configureChanges()
        if layout.mode == .changes { terminal.resignFocus() }
    }

    private func focusShell() {
        if case .shell = terminals.arrangement.focus, layout.mode != .changes { terminal.focus() }
    }

    private var workbenchCommands: some View {
        Group {
            Button("") { palette.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("") { perform(.agent) }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("") { perform(.split) }.keyboardShortcut("d", modifiers: [.command])
            Button("") { perform(.stack) }.keyboardShortcut("d", modifiers: [.command, .shift])
            Button("") { perform(.zoom) }.keyboardShortcut(.return, modifiers: [.command, .shift])
        }.frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }

    private func perform(_ action: WorkbenchAction) {
        palette = false
        switch action {
        case .task:
            if terminals.primaryContext != nil { worktreeCreation = WorktreeCreationRequest() }
        case .sidebar: sidebar.toggle()
        case .tools: tools = true
        case .changes: layout.showChanges()
        case .logs: panels.logcatVisible.toggle()
        case .mirror: model.toggleMirrorPane()
        default:
            layout.mode = .terminal
            switch action {
            case .shell: addTerminal()
            case .split: terminals.splitTerminal(stacked: false)
            case .stack: terminals.splitTerminal(stacked: true)
            case .zoom: terminals.arrangement.zoomed.toggle()
            case .source: terminals.showPane(.source)
            case .history: terminals.showPane(.history)
            case .agent: terminals.showPane(.agent)
            case .verify: terminals.showPane(.verification)
            default: break
            }
        }
    }

    private var sourceRoots: [String] {
        if let path = terminals.activeContext?.path, !path.isEmpty { return [path] }
        return model.projectPath.isEmpty ? [] : [model.projectPath] + model.config.resolvedSourceRoots(projectRoot: model.projectPath)
    }
    private func configureChanges() {
        let environment = terminals.activeContext.map { model.terminalEnvironment(for: $0) }
            ?? model.terminalEnvironment()
        changes.configure(roots: sourceRoots, active: layout.mode != .terminal, environment: environment)
    }

    /// Source search follows the active checkout, and the agent console needs the
    /// same value to tell whether its session is on another folder.
    private func configureSearch() {
        model.updateActiveCheckout(terminals.activeContext)
        model.refreshSearchRoots()
    }

    private func presentImageImport() {
        let context = terminals.directoryContext(projectPath: model.projectPath)
        guard !context.choices.isEmpty else { return }
        imageImportRequest = ImageImportRequest(choices: context.choices)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 980
            HStack(spacing: 8) {
                projectMenu
                WorktreeMenu(
                    projectName: terminals.primaryContext.map { URL(fileURLWithPath: $0.path).lastPathComponent }
                        ?? URL(fileURLWithPath: model.projectPath).lastPathComponent,
                    onOpen: { openWorktree($0) },
                    onNew: { worktreeCreation = WorktreeCreationRequest() },
                    onManage: { manageWorktrees = true },
                    onPrune: { pruneWorktrees() })
                Divider().frame(height: 18)
                devicePicker(compact: compact)
                iconButton("arrow.clockwise", help: L("Refresh ADB devices"),
                           id: ControlID.refreshDevices) { model.refreshDevices() }
                Spacer(minLength: 6)
                if !compact {
                    mirrorControls
                    screenshotControls
                }
                toolbarOverflow(compact: compact)
                buildMenu(compact: compact)
                if model.runningActionID != nil {
                    Button(role: .destructive) { model.cancelAction() } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderless)
                    .help(L("Stop Script"))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
        }
        .frame(height: 48)
        .font(AppFont.callout)
        .chromeBackground()
    }

    private func devicePicker(compact: Bool) -> some View {
        Menu {
            Button(L("No Device")) { model.chooseDevice("") }
                .disabled(model.selectedSerial.isEmpty)
            if !model.selectedSerial.isEmpty && !model.devices.contains(where: { $0.serial == model.selectedSerial }) {
                Button(L("%@ · Disconnected (waiting to reconnect)", model.selectedSerial)) {}
                    .disabled(true)
            }
            ForEach(model.devices) { device in
                Button {
                    model.chooseDevice(device.serial)
                } label: {
                    Text(device.serial == model.selectedSerial
                         ? "✓ \(model.deviceDisplayName(device.serial)) · \(device.serial)"
                         : "\(model.deviceDisplayName(device.serial)) · \(device.serial)")
                }
                .disabled(!device.ready)
            }
            Divider()
            Button(L("Refresh ADB devices")) { model.refreshDevices() }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(model.selectedDeviceReady ? Theme.success : Theme.idle)
                    .frame(width: 7, height: 7)
                Text(model.selectedSerial.isEmpty ? L("No Device") : model.deviceDisplayName(model.selectedSerial))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8))
            }
            .frame(width: compact ? 140 : 175, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help(L("Choose the active checkout's ADB device; each worktree keeps its own device"))
    }

    /// Primary action builds the selected worktree. The dropdown keeps every
    /// configured action reachable without another toolbar row.
    private func buildMenu(compact: Bool) -> some View {
        let actions = model.config.actions
        let primary = actions.first { $0.id == "build-install" }
            ?? actions.first { $0.id == "build" }
            ?? actions.first
        return Group {
            if let primary {
                Menu {
                    ForEach(actions) { action in
                        Button(action.title) { run(action) }
                            .disabled(actionDisabled(action))
                    }
                } label: {
                    if compact {
                        Image(systemName: primary.id == "build" ? "hammer" : "arrow.down.app")
                    } else {
                        Label(primary.title, systemImage: primary.id == "build" ? "hammer" : "arrow.down.app")
                            .lineLimit(1)
                    }
                } primaryAction: {
                    run(primary)
                }
                .menuStyle(.borderlessButton)
                .disabled(actionDisabled(primary))
                .help(primary.command)
            }
        }
    }

    private func actionDisabled(_ action: ActionConfig) -> Bool {
        model.runningActionID != nil || model.projectPath.isEmpty
            || (action.requiresDevice && !model.selectedDeviceReady)
            || terminals.activeContext.map { terminals.isInvalid($0.path) } == true
    }

    private func run(_ action: ActionConfig) {
        model.runAction(action, in: terminals.activeContext)
    }

    private func toolbarOverflow(compact: Bool) -> some View {
        Menu {
            if compact {
                Button(model.mirrorVisible ? L("Hide Mirror") : L("Mirror")) { model.toggleMirrorPane() }
                Button(L("Screenshot")) { model.captureScreenshot() }
                    .disabled(!model.canCaptureScreenshot)
                Button(L("Open Screenshot Folder")) { model.openScreenshotFolder() }
                Divider()
            }
            Button(L("Source Search")) { SourceBrowser.shared.show() }
                .semanticControl(ControlID.sourceSearch, role: .button, label: L("Source Search"))
            Button(L("Inspect")) { Task { await model.openPageInspector() } }
                .semanticControl(ControlID.inspect, role: .button, label: L("Inspect"))
            Button(L("Agent")) { openWindow(id: ACPConnectionView.windowID) }
                .semanticControl(ControlID.agent, role: .button, label: L("Agent"))
            Button(L("Import Image Resource")) { presentImageImport() }
                .disabled(model.projectPath.isEmpty)
            Divider()
            Button(L("Manage Worktrees…")) { manageWorktrees = true }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("More actions"))
    }

    @ViewBuilder private var projectMenu: some View {
        if model.projectPath.isEmpty {
            Button { model.chooseProject() } label: {
                Label(L("Choose Project…"), systemImage: "folder.badge.questionmark")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.warning)
            .disabled(model.runningActionID != nil)
            .help(L("Choose the Android project root; reads the optional .adby.json"))
        } else {
            Menu {
                if model.projectNeedsGit {
                    Text(L("This folder is not a Git repository"))
                    Button(L("Initialize Git Repository…")) { initializeCurrentProjectGit() }
                    Divider()
                } else if model.projectIsRepositorySubfolder {
                    Text(L("Project is inside repository %@",
                             URL(fileURLWithPath: model.projectRepositoryRoot).lastPathComponent))
                    Button(L("Use Repository Root…")) { useRepositoryRoot() }
                    Divider()
                }
                Button(L("Choose Project…")) { model.chooseProject() }
                    .disabled(model.runningActionID != nil)
                Divider()
                Button(L("Open in Finder")) { model.openProjectFolder() }
                Button(L("Open in VS Code")) {
                    EditorLauncher.openInVSCode(EditorTarget.directory(
                        activeCheckout: terminals.activeContext?.path,
                        projectRoot: model.projectPath))
                }
                .disabled(!EditorLauncher.canOpenInVSCode || model.projectPath.isEmpty)
                Button(L("Copy Path")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.projectPath, forType: .string)
                }
            } label: {
                Label(URL(fileURLWithPath: model.projectPath).lastPathComponent,
                      systemImage: model.projectNeedsGit ? "exclamationmark.triangle.fill" : "folder.fill")
                    .foregroundStyle(model.projectNeedsGit ? Theme.warning : Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: 170)
            .help(model.projectNeedsGit
                  ? L("This folder is not a Git repository. Terminals and worktrees are unavailable until it is initialized.")
                  : model.projectPath)
        }
    }

    private func useRepositoryRoot() {
        Task { @MainActor in
            _ = await model.useRepositoryRootForCurrentProject()
        }
    }

    private func initializeCurrentProjectGit() {
        do {
            try model.initializeCurrentProjectGit()
            terminals.configure(projectPath: model.projectPath)
            terminals.reloadWorktrees(repository: model.projectPath)
        } catch {
            let alert = NSAlert()
            alert.messageText = L("Could Not Initialize Git")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L("OK"))
            alert.runModal()
        }
    }

    private var mirrorControls: some View {
        Button { model.toggleMirrorPane() } label: {
            HStack(spacing: 6) {
                if model.isMirrorLaunching {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 10, height: 10)
                } else {
                    Circle().fill(model.isMirrorRunning ? Theme.success : Theme.idle)
                        .frame(width: 8, height: 8)
                }
                Text(model.mirrorVisible ? L("Hide Mirror") : L("Mirror")).lineLimit(1)
            }
        }
        .buttonStyle(.borderless)
        .help(mirrorStatusTitle)
    }

    private var screenshotControls: some View {
        HStack(spacing: 2) {
            Button { model.captureScreenshot() } label: {
                HStack(spacing: 5) {
                    if model.isCapturingScreenshot {
                        ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "camera")
                    }
                    Text(L("Screenshot")).lineLimit(1)
                }
            }
            .disabled(!model.canCaptureScreenshot)
            .buttonStyle(.borderless)
            .help(L("Capture the device screen and preview without saving"))
            Menu {
                Button(L("Open Screenshot Folder")) { model.openScreenshotFolder() }
                Button(L("Change Save Location…")) { model.chooseScreenshotFolder() }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Choose Screenshot Folder"))
        }
    }

    @ViewBuilder private var screenshotToast: some View {
        if let error = model.screenshotError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                Text(error).font(AppFont.callout).lineLimit(3).textSelection(.enabled)
                Button { model.dismissScreenshotFeedback() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
            .padding(10)
            .frame(maxWidth: 420, alignment: .leading)
            .floatingChrome()
            .padding(14)
        }
    }

    private var mirrorStatusTitle: String {
        if !model.selectedDeviceReady && !model.selectedSerial.isEmpty { return L("Device disconnected, waiting to recover") }
        if model.isMirrorLaunching { return L("Starting mirror…") }
        if model.mirrorVisible { return L("Hide the mirror column and stop mirroring") }
        return L("Show the device screen in a column on the right; click, drag, scroll and type to control it")
    }

    private func iconButton(_ symbol: String, active: Bool = false, help: String, id: String? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 18, height: 18)
                .foregroundStyle(active ? Theme.accent : Theme.text)
        }
        .buttonStyle(.borderless)
        .semanticControl(id, role: .button, label: help)
        .help(help)
    }

    // MARK: Terminal + task drawer

    private func startTerminal(in context: CheckoutContext) {
        terminal.start(directory: context.path,
                       environment: model.terminalEnvironment(for: context),
                       serial: model.deviceSerial(for: context.path))
    }

    private func startTerminal() {
        guard let context = terminals.activeContext else { return }
        startTerminal(in: context)
    }

    private func addTerminal(in context: CheckoutContext? = nil) {
        guard let context = context ?? terminals.activeContext ?? terminals.primaryContext,
              let controller = terminals.add(context: context) else { return }
        controller.start(directory: context.path,
                         environment: model.terminalEnvironment(for: context),
                         serial: model.deviceSerial(for: context.path))
    }

    private func openWorktree(_ context: CheckoutContext) {
        palette = false
        terminals.activateWorkspace(context)
        layout.load(projectPath: context.path)
        configureChanges()
        configureSearch()
    }

    private func closeTerminal(_ session: TerminalWorkspace.Session) {
        if session.controller.hasRunningJob {
            let alert = NSAlert()
            alert.messageText = L("Close terminal with a running task?")
            alert.informativeText = L("Closing this terminal will end its shell and may interrupt the running agent or command.")
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: L("Close Terminal"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        terminals.close(session.id)
        focusShell()
    }

    /// View bar, optional Git warning, compact session tabs, then the shell.
    private var terminalWorkspace: some View {
        VStack(spacing: 0) {
            if model.projectNeedsGit {
                gitWarning(
                    title: L("This folder is not a Git repository"),
                    detail: L("Terminals and worktrees require Git. Initialize this folder to enable them."),
                    action: L("Initialize Git Repository…")) { initializeCurrentProjectGit() }
            } else if model.projectIsRepositorySubfolder {
                gitWarning(
                    title: L("Project is inside repository %@",
                             URL(fileURLWithPath: model.projectRepositoryRoot).lastPathComponent),
                    detail: L("Changes, branches and worktrees use %@. Switch the project to the repository root for consistent Git information.",
                              model.projectRepositoryRoot),
                    action: L("Use Repository Root…")) { useRepositoryRoot() }
            }
            if terminals.sessions.count > 1, terminals.shellFreeContext == nil {
                SessionTabStrip(onClose: { closeTerminal($0) }, onAdd: { addTerminal() })
                Divider()
            }
            let root = terminals.activeContext?.path ?? ""
            let arrangement = terminals.arrangement
            WorkspaceCanvas(root: root, tree: arrangement.zoomed ? .leaf(arrangement.focus) : arrangement.tree)
                .id(root)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func gitWarning(title: String, detail: String, action: String,
                            perform: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(AppFont.caption.weight(.medium))
                Text(detail).font(.system(size: 10)).foregroundStyle(Theme.secondaryText)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Button(action) { perform() }
                .buttonStyle(.borderless)
                .font(AppFont.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Theme.warning.opacity(0.08))
    }

    /// A device rebind updates idle shells in place. Shells running a command
    /// keep their environment; the view bar shows a restart hint for them.
    private func updateTerminalDeviceBinding(_ change: DeviceBindingChange) {
        let target = GitWorktrees.canonical(change.checkoutPath) ?? change.checkoutPath
        for session in terminals.sessions {
            let path = GitWorktrees.canonical(session.context.path) ?? session.context.path
            guard !target.isEmpty, path == target else { continue }
            let updated = session.controller.applyDeviceSerial(
                change.serial, online: model.isDeviceReady(change.serial))
            if !updated && session.controller.hasRunningJob {
                DiagnosticLog.shared.info("terminal",
                    "Device changed while terminal \(session.number) is running a command; keeping its process environment")
            }
        }
    }

    /// A tab is bound to one checkout, so switching projects cannot rebind a
    /// linked worktree. Idle linked tabs are closed; running jobs are kept and
    /// the new project always gets a primary tab.
    private func reconcileTerminalsAfterProjectChange() {
        guard let primary = terminals.primaryContext else { return }
        for session in terminals.sessions where !session.context.isPrimary {
            if session.controller.hasRunningJob { continue }
            if terminals.sessions.count > 1 { terminals.close(session.id) }
        }
        if terminals.sessions.count == 1, let only = terminals.sessions.first,
           !only.context.isPrimary, !only.controller.hasRunningJob {
            terminals.setContext(primary, for: only.id)
        }
        if terminals.activeContext?.isPrimary == false, terminals.canAdd {
            addTerminal(in: primary)
        }
        if let session = terminals.sessions.first(where: { $0.context.isPrimary }) {
            let controller = session.controller
            guard !controller.hasRunningJob else { return }
            if !controller.hasStarted || controller.launchedProject != primary.path {
                controller.start(directory: primary.path,
                                 environment: model.terminalEnvironment(for: primary),
                                 serial: model.deviceSerial(for: primary.path))
            }
        }
    }

    private func removeWorktree(_ worktree: GitWorktree) {
        let alert = NSAlert()
        alert.messageText = L("Remove Worktree “%@”?", worktree.displayName)
        alert.informativeText = L("The folder must have no local changes. The branch is kept. Terminal tabs in this worktree will be closed.")
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Remove Worktree"))
        alert.buttons.last?.hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let bound = terminals.sessions.filter {
            GitWorktrees.canonical($0.context.path) == GitWorktrees.canonical(worktree.path)
        }
        if bound.contains(where: { $0.controller.hasRunningJob }) {
            let running = NSAlert()
            running.messageText = L("Close the running terminal in this worktree first")
            running.informativeText = L("A shell with an active command or agent is still attached to this worktree.")
            running.addButton(withTitle: L("OK"))
            running.runModal()
            return
        }
        Task { @MainActor in
            guard let primary = terminals.primaryContext else { return }
            var remaining = bound
            let hasOutsideTerminal = terminals.sessions.contains { session in
                !bound.contains { $0.id == session.id }
            }
            if !hasOutsideTerminal {
                if terminals.canAdd {
                    addTerminal(in: primary)
                } else if let first = remaining.first {
                    terminals.setContext(primary, for: first.id)
                    first.controller.start(directory: primary.path,
                                           environment: model.terminalEnvironment(for: primary),
                                           serial: model.deviceSerial(for: primary.path))
                    remaining.removeAll { $0.id == first.id }
                }
            }
            for session in remaining where terminals.sessions.count > 1 {
                terminals.close(session.id)
            }
            do {
                try await terminals.removeWorktree(worktree)
            } catch {
                let failure = NSAlert()
                failure.messageText = L("Could Not Remove Worktree")
                failure.informativeText = error.localizedDescription
                failure.addButton(withTitle: L("OK"))
                failure.runModal()
                terminals.reloadWorktrees(repository: terminals.repositoryRoot.isEmpty
                    ? model.projectPath : terminals.repositoryRoot)
            }
        }
    }

    private func pruneWorktrees() {
        let alert = NSAlert()
        alert.messageText = L("Prune Worktrees?")
        alert.informativeText = L("Removes records whose folders no longer exist. No checkout or branch is deleted.")
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Prune"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        Task { @MainActor in
            do {
                try await terminals.pruneWorktrees()
            } catch {
                let failure = NSAlert()
                failure.messageText = L("Could Not Prune Worktrees")
                failure.informativeText = error.localizedDescription
                failure.addButton(withTitle: L("OK"))
                failure.runModal()
            }
        }
    }

    private var terminalColumn: some View {
        terminalWorkspace
            .onAppear {
                if terminals.shellFreeContext == nil && !terminal.hasStarted { startTerminal() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                terminals.stopAll()
            }
    }

    private var terminalLocation: String {
        guard terminals.shellFreeContext == nil else { return "" }
        let path = terminal.currentDirectory
        let project = terminal.launchedProject
        if !project.isEmpty, path == project || path.hasPrefix(project + "/") {
            let name = (project as NSString).lastPathComponent
            let parts = path.dropFirst(project.count).split(separator: "/")
            switch parts.count {
            case 0: return name
            case 1: return name + "/" + parts[0]
            default: return name + "/…/" + parts[parts.count - 1]
            }
        }
        if path == NSHomeDirectory() { return "~" }
        return (path as NSString).lastPathComponent
    }

    private var consoleOutput: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(model.console.isEmpty ? L("Choose a project and connect a device, then run the build and install script.") : model.console)
                    .font(AppFont.mono)
                    .foregroundStyle(model.console.isEmpty ? Theme.secondaryText : Theme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .id("console-bottom")
            }
            .background(Theme.surface)
            .overlay(alignment: .topTrailing) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.console, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .disabled(model.console.isEmpty)
                .help(L("Copy task output text"))
                .padding(8)
            }
            .onChange(of: model.console.count) { _ in
                proxy.scrollTo("console-bottom", anchor: .bottom)
            }
        }
    }
    // MARK: Status bar

    /// Rarely-read chrome: the status text stays on the left, every control on
    /// the right is icon-only. Package and PID details live in diagnostics and
    /// Logcat instead of consuming width here.
    private var statusBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
            Text(model.deviceMessage)
                .lineLimit(1)
                .help(statusHelp)
            if model.configHasError, !model.configMessage.isEmpty {
                Text("· " + model.configMessage)
                    .lineLimit(1)
                    .help(model.configMessage)
            }
            if !terminalLocation.isEmpty {
                Text(terminalLocation)
                    .font(AppFont.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(terminal.currentDirectory)
            }
            Spacer(minLength: 8)
            Button { openWindow(id: KeyboardShortcutsView.windowID) } label: {
                Image(systemName: "keyboard")
            }
            .buttonStyle(.borderless)
            .help(L("Keyboard Shortcuts…"))
            diagnosticsMenu
            appearanceMenu
            languageMenu
        }
        .font(AppFont.caption)
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .chromeBackground()
    }

    private var statusHelp: String {
        guard !model.configMessage.isEmpty else { return model.deviceMessage }
        return model.deviceMessage + "\n" + model.configMessage
    }

    private var appearanceMenu: some View {
        Menu {
            appearanceOption(L("System"), value: "system", icon: "circle.lefthalf.filled")
            appearanceOption(L("Light"), value: "light", icon: "sun.max")
            appearanceOption(L("Dark"), value: "dark", icon: "moon")
        } label: {
            Image(systemName: appearanceIcon)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Interface appearance; both light and dark use soft, low-contrast colors"))
    }

    private func appearanceOption(_ title: String, value: String, icon: String) -> some View {
        Button { appearance = value } label: {
            if appearance == value { Label(title, systemImage: "checkmark") }
            else { Label(title, systemImage: icon) }
        }
    }

    private var appearanceIcon: String {
        switch appearance {
        case "light": return "sun.max"
        case "dark": return "moon"
        default: return "circle.lefthalf.filled"
        }
    }

    private var languageMenu: some View {
        Menu {
            ForEach(AppLanguage.allCases, id: \.self) { value in
                Button { language.select(value) } label: {
                    if language.preference == value { Label(value.displayName, systemImage: "checkmark") }
                    else { Text(value.displayName) }
                }
            }
        } label: {
            Image(systemName: "globe")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Interface language"))
        // Menu items otherwise keep their old titles after a language switch.
        .id(language.language)
    }

    private var diagnosticsMenu: some View {
        Menu {
            Button(L("Open Log Folder")) { Diagnostics.openLogFolder() }
            Button(L("Show Current Log in Finder")) { Diagnostics.revealCurrentLog() }
            Button(L("Copy Log Folder Path")) { Diagnostics.copyLogPath() }
            Divider()
            Button(L("Export Diagnostic Bundle…")) { Diagnostics.exportBundle() }
        } label: {
            Image(systemName: "doc.text.magnifyingglass")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Diagnostic logs: export a diagnostic bundle and attach it when reporting an issue"))
    }
}


/// Main content with a collapsible, height-resizable drawer below it. The
/// header bar is always visible; the drawer body only when expanded.
private struct BottomDrawer<Content: View, Header: View, Drawer: View>: View {
    @Binding var isExpanded: Bool
    let showHeader: Bool
    @AppStorage("adby.drawerHeight") private var height = 160.0
    @State private var dragStartHeight: Double?
    private let content: Content
    private let header: Header
    private let drawer: Drawer
    private let minHeight = 80.0
    private let headerHeight = 28.0
    private let minContentHeight = 140.0

    init(isExpanded: Binding<Bool>, showHeader: Bool = true,
         @ViewBuilder content: () -> Content,
         @ViewBuilder header: () -> Header, @ViewBuilder drawer: () -> Drawer) {
        _isExpanded = isExpanded
        self.showHeader = showHeader
        self.content = content()
        self.header = header()
        self.drawer = drawer()
    }

    var body: some View {
        GeometryReader { geo in
            let maxHeight = max(Double(geo.size.height) - headerHeight - minContentHeight, minHeight)
            VStack(spacing: 0) {
                content.frame(maxHeight: .infinity)
                if showHeader {
                    if isExpanded { handle(maxHeight: maxHeight) } else { Divider() }
                    header
                    if isExpanded {
                        Divider()
                        drawer.frame(height: CGFloat(min(max(height, minHeight), maxHeight)))
                    }
                }
            }
        }
        .coordinateSpace(name: "adby.drawer")
    }

    private func handle(maxHeight: Double) -> some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(height: 1)
            .frame(height: 5)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("adby.drawer"))
                .onChanged { value in
                    let start = dragStartHeight ?? min(max(height, minHeight), maxHeight)
                    dragStartHeight = start
                    height = min(max(start - Double(value.translation.height), minHeight), maxHeight)
                }
                .onEnded { _ in dragStartHeight = nil })
    }
}/// Lets the title bar share the window's paper/charcoal background.
struct WindowThemer: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.backgroundColor = Theme.NS.canvas
        }
    }
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Sheet payload so the directory snapshot is fixed when the toolbar button is
/// pressed, not re-evaluated while the sheet is open.
private struct ImageImportRequest: Identifiable {
    let id = UUID()
    let choices: [WorkspaceDirectoryChoice]
}

private struct WorktreeCreationRequest: Identifiable {
    let id = UUID()
    var revision: String? = nil
}
#endif
