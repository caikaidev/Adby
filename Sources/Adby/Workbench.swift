#if os(macOS)
import SwiftUI
import AppKit
import AdbyCore

@MainActor
enum WorkspaceMetadata {
    static func setName(_ name: String, for path: String) {
        var names = UserDefaults.standard.dictionary(forKey: "adby.taskNames") as? [String: String] ?? [:]
        names[path] = name
        UserDefaults.standard.set(names, forKey: "adby.taskNames")
    }

    static func title(_ context: CheckoutContext) -> String {
        let names = UserDefaults.standard.dictionary(forKey: "adby.taskNames") as? [String: String]
        return names?[context.path] ?? context.displayName
    }
}

extension Notification.Name {
    static let adbyDraft = Notification.Name("adby.draft")
    static let adbyLocate = Notification.Name("adby.locate")
    static let adbyBranch = Notification.Name("adby.branch")
}

enum WorkbenchAction: String, CaseIterable, Identifiable {
    case task, agent, shell, split, stack, zoom, source, changes, history, verify, logs, mirror, sidebar, tools
    var id: String { rawValue }
    var title: String {
        switch self {
        case .task: return L("New task")
        case .agent: return L("Agent")
        case .shell: return L("New Terminal")
        case .split: return L("Split right")
        case .stack: return L("Split down")
        case .zoom: return L("Toggle pane zoom")
        case .source: return L("Source Search")
        case .changes: return L("Changes")
        case .history: return L("History")
        case .verify: return L("Verification")
        case .logs: return L("Show Logcat")
        case .mirror: return L("Mirror")
        case .sidebar: return L("Workspaces")
        case .tools: return L("Android toolchain")
        }
    }

    var symbol: String {
        switch self {
        case .task: return "plus"
        case .agent: return "sparkles"
        case .shell: return "terminal"
        case .split: return "rectangle.split.2x1"
        case .stack: return "rectangle.split.1x2"
        case .zoom: return "arrow.up.left.and.arrow.down.right"
        case .source: return "doc.text.magnifyingglass"
        case .changes: return "arrow.triangle.branch"
        case .history: return "clock.arrow.circlepath"
        case .verify: return "checkmark.seal"
        case .logs: return "list.bullet.rectangle"
        case .mirror: return "iphone.gen3"
        case .sidebar: return "sidebar.leading"
        case .tools: return "wrench.and.screwdriver"
        }
    }
}

struct WorkbenchPalette: View {
    @EnvironmentObject private var terminals: TerminalWorkspace
    let perform: (WorkbenchAction) -> Void
    let open: (CheckoutContext) -> Void
    @State private var query = ""
    @FocusState private var typing: Bool
    private var commands: [WorkbenchAction] {
        WorkbenchAction.allCases.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }
    private var tasks: [CheckoutContext] {
        terminals.workspaces.filter { query.isEmpty || WorkspaceMetadata.title($0).localizedCaseInsensitiveContains(query)
            || $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack {
            TextField(L("Find an action or workspace"), text: $query)
                .textFieldStyle(.roundedBorder).focused($typing)
                .onSubmit {
                    if let first = commands.first { perform(first) }
                    else if let first = tasks.first { open(first) }
                }
            List {
                ForEach(commands) { action in
                    Button { perform(action) } label: {
                        Label(action.title, systemImage: action.symbol).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Section(L("Workspaces")) {
                    ForEach(tasks) { context in
                        Button(WorkspaceMetadata.title(context)) { open(context) }.buttonStyle(.plain)
                    }
                }
            }
        }.padding(12).frame(width: 430, height: 385).onAppear { typing = true }
    }
}

struct WorkspaceSidebar: View {
    @EnvironmentObject private var terminals: TerminalWorkspace
    @EnvironmentObject private var agents: AgentSessionStore
    @EnvironmentObject private var checks: VerificationStore
    @EnvironmentObject private var model: AdbyModel
    let open: (CheckoutContext) -> Void
    let newTask: () -> Void
    let manage: () -> Void
    @AppStorage("adby.archivedWorkspaces") private var archivedData = Data()
    @State private var showArchived = false

    private var archived: Set<String> {
        (try? JSONDecoder().decode(Set<String>.self, from: archivedData)) ?? []
    }
    private func toggleArchive(_ path: String) {
        var paths = archived
        if !paths.insert(path).inserted { paths.remove(path) }
        archivedData = (try? JSONEncoder().encode(paths)) ?? Data()
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(L("Workspaces")).font(AppFont.headline)
                Spacer()
                Button(action: newTask) { Image(systemName: "plus") }.help(L("New task"))
                    .disabled(terminals.primaryContext == nil)
            }.padding(.horizontal, 10).padding(.top, 10)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(terminals.workspaces) { context in
                        if showArchived || !archived.contains(context.path) || terminals.activeContext?.path == context.path {
                            row(context)
                        }
                    }
                }.padding(.horizontal, 6)
            }
            if !archived.isEmpty { Toggle(L("Show archived"), isOn: $showArchived) }
            Button(L("Manage Worktrees…"), action: manage).padding(.bottom, 10)
        }.buttonStyle(.borderless).font(AppFont.caption).frame(width: 186).background(Theme.panel)
    }

    private func row(_ context: CheckoutContext) -> some View {
        let path = context.path
        let selected = terminals.activeContext?.path == path
        let agent = agents.entry(for: path)?.model
        let count = terminals.status(for: path)?.changedCount ?? 0
        return Button { open(context) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: context.isPrimary ? "house" : "arrow.triangle.branch")
                    Text(WorkspaceMetadata.title(context)).font(AppFont.callout.weight(.medium))
                    Spacer()
                    if count > 0 { Text("\(count)").monospacedDigit() }
                }
                if WorkspaceMetadata.title(context) != context.displayName {
                    Text(context.displayName).foregroundStyle(Theme.secondaryText)
                }
                if agent?.permissionPrompts.isEmpty == false {
                    Label(L("Approval needed"), systemImage: "hand.raised").foregroundStyle(Theme.warning)
                } else if agent?.isPrompting == true {
                    Label(agent?.displayName ?? L("Agent"), systemImage: "hourglass").foregroundStyle(Theme.accent)
                } else if let run = checks.runs[path] {
                    Label(run.status, systemImage: "checkmark.seal").foregroundStyle(run.color)
                } else {
                    let serial = model.deviceSerial(for: path)
                    Text(serial.isEmpty ? L("No device") : serial).foregroundStyle(Theme.secondaryText)
                }
            }.lineLimit(1).truncationMode(.middle).padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Theme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(path)
        .contextMenu {
            if !context.isPrimary {
                Button(archived.contains(path) ? L("Restore workspace") : L("Archive workspace")) {
                    toggleArchive(path)
                }
            }
            Button(L("Reveal in Finder")) { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) }
        }
    }
}

struct WorkspaceCanvas: View {
    @EnvironmentObject private var terminals: TerminalWorkspace
    @EnvironmentObject private var agents: AgentSessionStore
    @EnvironmentObject private var model: AdbyModel
    let root: String
    let tree: WorkspaceTree

    var body: some View {
        switch tree {
        case .leaf(let leaf): pane(leaf)
        case .split(let stacked, let a, let b):
            if stacked {
                VSplitView { child(a); child(b) }
            } else {
                HSplitView { child(a); child(b) }
            }
        }
    }

    // Erase only the recursive boundary; a session's controller outlives its NSView.
    private func child(_ node: WorkspaceTree) -> AnyView {
        AnyView(WorkspaceCanvas(root: root, tree: node).frame(minWidth: 110, minHeight: 85))
    }

    private func title(_ leaf: WorkspaceLeaf) -> String {
        switch leaf {
        case .shell(let id):
            let session = terminals.sessions.first { $0.id == id }
            let title = session?.controller.title ?? ""
            return terminals.customTitles[id] ?? (title.isEmpty ? L("Terminal") + " \(session?.number ?? 1)" : title)
        case .agent: return L("Agent")
        case .history: return L("History")
        case .verification: return L("Verification")
        case .source: return L("Source Search")
        case .empty: return L("Workspaces")
        }
    }

    private func pane(_ leaf: WorkspaceLeaf) -> some View {
        let focused = terminals.arrangement.focus == leaf
        let multiple = terminals.arrangement.tree.leaves.count > 1
        return VStack(spacing: 0) {
            HStack(spacing: 7) {
                Button(title(leaf)) { terminals.showPane(leaf) }
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(focused ? Theme.accent : Theme.secondaryText)
                Spacer(minLength: 0)
                Menu {
                    Button(L("Split right")) { terminals.showPane(leaf); terminals.splitTerminal(stacked: false) }
                        .disabled(!terminals.canAdd)
                    Button(L("Split down")) { terminals.showPane(leaf); terminals.splitTerminal(stacked: true) }
                        .disabled(!terminals.canAdd)
                    Divider()
                    Button(L("Agent")) { terminals.showPane(leaf); terminals.showPane(.agent, split: false) }
                    Button(L("History")) { terminals.showPane(leaf); terminals.showPane(.history, split: false) }
                    Button(L("Verification")) { terminals.showPane(leaf); terminals.showPane(.verification, split: true) }
                    Button(L("Source Search")) { terminals.showPane(leaf); terminals.showPane(.source, split: false) }
                } label: { Image(systemName: "rectangle.split.2x1") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("Split"))
                if multiple {
                    Button { terminals.showPane(leaf); terminals.arrangement.zoomed.toggle() } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }.help(L("Toggle pane zoom"))
                }
                if multiple || leaf != .shell(terminals.selectedID) && leaf != .empty {
                    Button { terminals.hidePane(leaf) } label: { Image(systemName: "xmark") }
                        .help(L("Hide pane (keep session running)"))
                }
            }.buttonStyle(.borderless).font(AppFont.caption).padding(.horizontal, 9)
                .frame(height: 27).background(Theme.panel)
            Divider()
            content(leaf).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                .simultaneousGesture(TapGesture().onEnded {
                    if !focused, terminals.arrangement.tree.leaves.contains(leaf) { terminals.showPane(leaf) }
                })
        }
    }

    @ViewBuilder private func content(_ leaf: WorkspaceLeaf) -> some View {
        switch leaf {
        case .shell(let id):
            if let session = terminals.sessions.first(where: { $0.id == id && $0.context.path == root }) {
                EmbeddedTerminalView(controller: session.controller).id(id)
                    .onAppear { if terminals.arrangement.focus == leaf { session.controller.focus() } }
            }
        case .agent:
            if let entry = agents.entry(for: root) {
                ACPConnectionView(embedded: true).environmentObject(entry.model).id(root)
                    .onAppear {
                        if entry.model.projectPath != root { entry.model.attach(projectPath: root) }
                    }
            } else {
                Button(L("Open Agent")) { agents.open(root) }
                    .disabled(!agents.canAdd || root.isEmpty)
                    .help(L("Maximum of %@ agent sessions", agents.maximumSessions))
                    .onAppear { if agents.canAdd && !root.isEmpty { agents.open(root) } }
            }
        case .history:
            HistoryPane(root: root) { NotificationCenter.default.post(name: .adbyBranch, object: $0) }.id(root)
        case .verification: VerificationPane(root: root).id(root)
        case .source: WorkspaceSourcePane(root: root).id(root)
        case .empty:
            VStack {
                Text(L("Maximum of %@ terminals", terminals.maximumSessions))
                Text(L("Close a terminal before opening another checkout.")).font(AppFont.caption)
                Button(L("History")) { terminals.showPane(.history) }
                Button(L("Agent")) { terminals.showPane(.agent) }
            }
        }
    }
}

struct WorkspaceSourcePane: View {
    let root: String
    @StateObject private var browser = SourceBrowser()
    @EnvironmentObject private var model: AdbyModel
    @EnvironmentObject private var terminals: TerminalWorkspace
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 6) {
            TextField(L("Search project sources"), text: $browser.query)
                .textFieldStyle(.roundedBorder).focused($searching)
            VSplitView {
                List(browser.orderedHits) { hit in
                    Button {
                        browser.previewInPane(path: hit.path, line: hit.line)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(browser.displayPath(for: hit.path)).lineLimit(1).truncationMode(.middle)
                            if !hit.preview.isEmpty { Text(hit.preview).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).font(AppFont.caption)
                }.frame(minHeight: 55, idealHeight: 135)
                VStack {
                    HStack {
                        Text(browser.path.isEmpty ? browser.status : browser.displayPath(for: browser.path))
                            .lineLimit(1).truncationMode(.middle).font(AppFont.caption)
                        Spacer()
                        Button(L("Add to Agent")) {
                            NotificationCenter.default.post(name: .adbyDraft, object: "\(browser.path):\(browser.line)")
                        }.disabled(browser.path.isEmpty)
                    }
                    if !browser.previewStatus.isEmpty { Text(browser.previewStatus).font(AppFont.caption) }
                    SourceTextView(text: browser.text, tokens: browser.tokens, line: browser.line,
                                   revision: browser.revision, query: browser.query, onReady: { browser.preview = $0 })
                }.frame(minHeight: 80)
            }
        }.padding(8)
        .onAppear {
            browser.configure(roots: model.searchRoots(for: terminals.activeContext))
            browser.beginPane()
            searching = true
        }
        .onDisappear { browser.cancel() }
    }
}
#endif
