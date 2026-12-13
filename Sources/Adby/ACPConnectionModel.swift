#if os(macOS)
import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import AdbyAgentKit
import AdbyCore

/// Host state for the agent window. The JSON registry supplies the command,
/// arguments and environment; the main window supplies the working directory.
/// Connecting is automatic once the window is attached to a project.
@MainActor
final class ACPConnectionModel: ObservableObject {
    enum Status: Equatable {
        case idle
        case connecting
        case connected

        var isBusy: Bool { self == .connecting }
    }

    enum EntryKind {
        case user, assistant, thought, tool, system, plan
    }

    struct ToolDetail: Equatable {
        enum Kind { case text, diff }
        var kind: Kind
        var text: String?
        var path: String?
        var oldText: String?
        var newText: String?
        /// Tail excerpt when the output was truncated (`text` holds the head).
        var tailText: String? = nil
        /// Bytes omitted between head and tail; 0 = not truncated.
        var omittedBytes: Int = 0
        /// Temp file holding the complete output when truncated.
        var fullLogURL: URL? = nil
    }

    struct PermissionPrompt: Identifiable {
        let id: UUID
        var title: String
        var kind: String
        var command: String?
        var details: [ToolDetail]
        var options: [ACPPermissionOption]
        var project: String
        var agent: String
        var request: ACPPermissionRequest
    }

    struct Entry: Identifiable {
        let id = UUID()
        var kind: EntryKind
        var text: String
        var toolCallID: String? = nil
        var toolTitle: String? = nil
        var toolKind: String? = nil
        var toolStatus: String? = nil
        var toolCommand: String? = nil
        var toolDetails: [ToolDetail] = []
        var toolLocations: [ACPToolCallLocation] = []
        var planEntries: [ACPPlanEntry] = []
        /// How the prompt round settled ("end_turn", "cancelled", "error");
        /// stamped on the user row by `finishPrompt` so a turn keeps its
        /// terminal state even after the error banner is dismissed.
        var turnStopReason: String? = nil
    }

    struct Attachment: Identifiable {
        enum Kind {
            case image(data: Data, mimeType: String)
            case file(URL)
        }

        let id = UUID()
        var name: String
        var kind: Kind

        var image: NSImage? {
            guard case .image(let data, _) = kind else { return nil }
            return NSImage(data: data)
        }

        var isImage: Bool {
            if case .image = kind { return true }
            return false
        }

        var block: ACPContentBlock {
            switch kind {
            case .image(let data, let mimeType):
                return .image(data: data.base64EncodedString(), mimeType: mimeType)
            case .file(let url):
                return .resourceLink(uri: url.absoluteString, name: url.lastPathComponent)
            }
        }
    }

    /// Result of placing app content into the composer without sending it.
    struct ComposeOutcome: Equatable {
        var attachmentsAdded: Int
        var attachmentsSkipped: Int
        /// The agent is running another turn; the user sends when it is idle.
        var isBusy: Bool
        var overLimit: Bool
    }

    /// Which request produced an error. The banner uses it so a bare
    /// "Internal error" from the agent becomes actionable.
    enum AgentOperation: Equatable {
        case connecting, sendingPrompt, cancellingPrompt, switchingModel
        case loadingSessions, openingSession, creatingSession, readingRegistry

        var label: String {
            switch self {
            case .connecting: return L("connecting")
            case .sendingPrompt: return L("sending the prompt")
            case .cancellingPrompt: return L("cancelling the prompt")
            case .switchingModel: return L("switching the model or mode")
            case .loadingSessions: return L("loading session history")
            case .openingSession: return L("opening the session")
            case .creatingSession: return L("starting a new session")
            case .readingRegistry: return L("reading the agent registry")
            }
        }
    }

    struct AgentErrorPresentation: Equatable {
        var message: String
        var detail: String?
    }

    /// One model's persisted keys. The primary checkout uses the historical
    /// unsuffixed keys; each worktree-scoped model appends a per-checkout
    /// suffix so agent choice, registry and remembered session never collide.
    private struct StorageKeys {
        let agent: String
        let registry: String
        let lastSession: String

        init(suffix: String) {
            agent = "adby.acp.agent" + suffix
            registry = "adby.acp.registryPath" + suffix
            lastSession = "adby.acp.lastSession" + suffix
        }
    }

    private let keys: StorageKeys

    private struct SavedSession: Codable {
        var path: String
        var sessionId: String
    }

    @Published var promptText = ""
    @Published private(set) var attachments: [Attachment] = []
    @Published private(set) var status: Status = .idle
    @Published private(set) var agentName = ""
    @Published private(set) var protocolVersion = 0
    @Published private(set) var authMethod: String?
    @Published private(set) var sessionId: String?
    @Published private(set) var configOptions: [ACPSessionConfigOption] = []
    @Published private(set) var transcript: [Entry] = []
    @Published private(set) var isPrompting = false
    /// The stop request is in flight; the composer stays blocked until the
    /// agent finishes or the watchdog releases it.
    @Published private(set) var isCancelling = false
    @Published private(set) var usage: String?
    /// Commands advertised by the connected agent (`available_commands_update`).
    @Published private(set) var availableCommands: [ACPAvailableCommand] = []
    /// Title reported by `session_info_update`; the header prefers it.
    @Published private(set) var sessionTitle: String?
    /// Auth methods from initialize; the banner offers the terminal-auth one.
    @Published private(set) var authMethods: [ACPAuthMethod] = []
    @Published private(set) var isLoggingIn = false
    /// Permission requests waiting for an inline answer. The host callback
    /// suspends until the user picks an option (or the timeout rejects it).
    @Published private(set) var permissionPrompts: [PermissionPrompt] = []
    /// The model Adby would use for a fresh/restored session, read from the
    /// agent's own config/recents. Also shown in the model menu for auditability.
    @Published private(set) var preferredModel: String?
    /// Increments after every prompt request settles (success, error or cancel).
    /// Review automation waits for this to detect "the agent finished".
    @Published private(set) var completedPromptCount = 0
    @Published private(set) var lastPromptStopReason: String?
    @Published private(set) var errorText: String?
    /// Raw agent code/message behind `errorText` (tooltip / copy details).
    @Published private(set) var errorDetail: String?
    /// The last prompt failed and can be re-sent to the same session.
    @Published private(set) var canRetryLastPrompt = false
    @Published private(set) var registryURL: String?
    @Published private(set) var agents: [ACPAgentDefinition] = []
    @Published private(set) var selectedAgentName: String?
    @Published private(set) var registryMessage: String?
    @Published private(set) var projectPath = ""
    /// Effective cwd of the current ACP session. Usually the project, but a
    /// review can deliberately start a session in the active terminal directory.
    @Published private(set) var sessionDirectory = ""
    @Published private(set) var sessions: [ACPSessionSummary] = []
    @Published private(set) var isLoadingSessions = false
    /// Advertised by the agent on initialize; inline image blocks are only sent when true.
    @Published private(set) var supportsImages = false

    /// The directory new, loaded and listed sessions use. It starts at the
    /// project root and only changes when an operation explicitly chooses one.
    private var sessionURL: URL? {
        let path = sessionDirectory.isEmpty ? projectPath : sessionDirectory
        return path.isEmpty ? nil : URL(fileURLWithPath: Self.expanded(path))
    }

    /// Validates `fs/write_text_file` against the cwd of the session that asked.
    private var workspaceRoots: SessionWorkspaceRoots?

    private let defaults: UserDefaults
    /// Commands agents advertised last time: the update only follows
    /// `session/new`, so resuming a chat would otherwise offer an empty
    /// slash menu.
    private let commandStore: ACPAgentCommandStore
    private var client: ACPAgentClient?
    private var connectionID = UUID()
    var workspaceEnvironment: ((String) -> [String: String])?
    @Published private(set) var launchedSerial = ""
    @Published private(set) var supportsList = false
    @Published private(set) var supportsLoad = false
    @Published private(set) var supportsFork = false
    @Published private(set) var nextCursor: String?
    private var connectionTask: Task<Void, Never>?
    private var hasAttached = false
    private var launchCommand: String?
    private var launchArguments: [String] = ["acp"]
    private var launchEnvironment: [String: String] = [:]
    private var savedSession: SavedSession?
    /// One-shot resume requested from the menu while auto-resume is off.
    private var resumeNextConnection = false
    private var pendingAssistant = ""
    private var assistantFlushTask: Task<Void, Never>?
    private var pendingThought = ""
    private var thoughtFlushTask: Task<Void, Never>?
    /// Bumped on every prompt send and forced stop so a late response cannot
    /// mutate the state of a newer turn.
    private var promptGeneration = 0
    private let cancelWatchdog = CancelWatchdog()
    private var lastPromptBlocks: [ACPContentBlock] = []
    /// The user text of the prompt in flight, so mid-turn echoes of the same
    /// message (some agents re-emit it, for example after an internal error)
    /// are dropped instead of duplicated. Cleared in `finishPrompt`.
    private var activePromptUserText: String?
    /// Transcript to restore when a reconnect fails after the view is cleared.
    private var transcriptBackup: [Entry]?
    /// While `session/fork` replays the new session, its id is only known from
    /// the response; accept updates for the unknown session in that window.
    private var isForkingSession = false
    /// Test hook: 5 seconds matches the point where a healthy agent has either
    /// finished or answered `session/cancel`.
    var cancelTimeoutNanoseconds: UInt64 = 5_000_000_000
    /// A permission card cannot block the agent forever.
    var permissionTimeoutNanoseconds: UInt64 = 120_000_000_000

    /// Restarting the app opens a fresh chat by default: resuming a finished
    /// conversation on launch made the window replay its whole history. Turn
    /// this on to pick the last session back up automatically; the sessions
    /// sidebar and "Resume Last Session" still resume on demand.
    @Published var restoreLastSession: Bool {
        didSet {
            defaults.set(restoreLastSession, forKey: "adby.acp.restoreLastSession")
        }
    }

    private var permissionWaiters: [UUID: CheckedContinuation<ACPPermissionDecision, Never>] = [:]
    private var permissionTimers: [UUID: Task<Void, Never>] = [:]
    private var permissionRules: ACPPermissionRuleStore
    /// The last model picked in this app, per agent: `session/new` would
    /// otherwise fall back to the agent's platform default.
    private let modelMemory: AgentModelMemory

    init(defaults: UserDefaults = .standard, storageKeySuffix: String = "") {
        self.defaults = defaults
        self.keys = StorageKeys(suffix: storageKeySuffix)
        self.permissionRules = ACPPermissionRuleStore(defaults: defaults)
        self.commandStore = ACPAgentCommandStore(defaults: defaults)
        self.modelMemory = AgentModelMemory(defaults: defaults)
        self.restoreLastSession =
            defaults.object(forKey: "adby.acp.restoreLastSession") as? Bool ?? false
        self.selectedAgentName = defaults.string(forKey: keys.agent)
        self.registryURL = defaults.string(forKey: keys.registry)
        if let data = defaults.data(forKey: keys.lastSession) {
            self.savedSession = try? JSONDecoder().decode(SavedSession.self, from: data)
        }
    }

    // MARK: - Derived state

    var isConnected: Bool { status == .connected }

    var canSend: Bool {
        isConnected
            && !isPrompting
            && (!promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    /// Selected acp.json entry before connecting, the agent's own name after.
    /// The acp.json entry name wins because an agent's `agentInfo.name` can be
    /// a generic SDK name unrelated to the configured entry.
    var displayName: String {
        if let selectedAgentName, !selectedAgentName.isEmpty { return selectedAgentName }
        if !agentName.isEmpty { return agentName }
        return "ACP"
    }

    var projectName: String {
        projectPath.isEmpty ? L("No project selected") : URL(fileURLWithPath: projectPath).lastPathComponent
    }

    /// Effective session directory, falling back to the project before the first
    /// connection so the header never shows an empty folder.
    var sessionPath: String {
        sessionDirectory.isEmpty ? projectPath : sessionDirectory
    }

    var sessionName: String {
        sessionPath.isEmpty ? L("No project selected") : URL(fileURLWithPath: sessionPath).lastPathComponent
    }

    var isSessionOutsideProject: Bool {
        guard !projectPath.isEmpty, !sessionPath.isEmpty else { return false }
        let project = URL(fileURLWithPath: projectPath).standardizedFileURL.resolvingSymlinksInPath().path
        let session = URL(fileURLWithPath: sessionPath).standardizedFileURL.resolvingSymlinksInPath().path
        return session != project && !session.hasPrefix(project + "/")
    }

    /// A linked worktree is on screen but the session still points at another
    /// folder. The primary checkout is the default and never triggers this, so
    /// the warning only appears when the user moved to a worktree tab.
    func sessionIsOnOtherCheckout(active: String, activeIsPrimary: Bool) -> Bool {
        Self.sessionIsOnOtherCheckout(active: active, activeIsPrimary: activeIsPrimary,
                                      sessionPath: sessionPath)
    }

    static func sessionIsOnOtherCheckout(active: String, activeIsPrimary: Bool,
                                         sessionPath: String) -> Bool {
        guard !activeIsPrimary, !active.isEmpty, !sessionPath.isEmpty else { return false }
        guard let target = GitWorktrees.canonical(active),
              let session = GitWorktrees.canonical(sessionPath) else { return false }
        return target != session
    }

    var statusText: String {
        switch status {
        case .idle: return L("Not connected")
        case .connecting: return L("Starting agent…")
        case .connected: return L("Connected")
        }
    }

    var modeOption: ACPSessionConfigOption? {
        configOptions.first { $0.category == "mode" || $0.id == "mode" }
    }

    var modelOption: ACPSessionConfigOption? {
        configOptions.first { $0.category == "model" || $0.id == "model" }
    }

    // MARK: - Attach and agent selection

    /// Called when the window appears and when the main window's project changes.
    /// A project switch reconnects so the agent works in the new directory; a
    /// window reopen keeps the live connection and its session.
    func attach(projectPath: String) {
        let pathChanged = !projectPath.isEmpty && self.projectPath != projectPath
        if !projectPath.isEmpty { self.projectPath = projectPath }
        let firstAttach = !hasAttached
        hasAttached = true
        if firstAttach || pathChanged { sessionDirectory = projectPath }
        loadDefaultRegistry(projectPath: projectPath.isEmpty ? nil : projectPath)
        if firstAttach {
            connectIfNeeded()
        } else if pathChanged {
            connect()
        } else {
            connectIfNeeded()
        }
    }

    func retry() {
        guard hasAttached, !projectPath.isEmpty, !status.isBusy else { return }
        connect()
    }

    /// Re-reads the previously imported file if it still exists, otherwise
    /// probes the known host locations for an `agent_servers` map.
    func loadDefaultRegistry(projectPath: String? = nil) {
        if let path = registryURL {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: url.path) {
                importRegistry(url, reconnect: false)
                return
            }
        }
        guard let found = ACPAgentRegistry.discover(projectPath: projectPath) else { return }
        apply(found.registry, url: found.url)
    }

    func importRegistry(_ url: URL) {
        importRegistry(url, reconnect: true)
    }

    private func importRegistry(_ url: URL, reconnect: Bool) {
        do {
            apply(try ACPAgentRegistry.load(from: url), url: url)
            clearError()
        } catch {
            present(error, operation: .readingRegistry)
            return
        }
        if reconnect, hasAttached, !projectPath.isEmpty, !status.isBusy { connect() }
    }

    func selectAgent(_ name: String) {
        guard let agent = agents.first(where: { $0.name == name }) else { return }
        // Re-picking the current entry must not tear down a live session.
        guard agent.name != selectedAgentName else { return }
        selectedAgentName = agent.name
        defaults.set(agent.name, forKey: keys.agent)
        guard let command = agent.command else { return }
        launchCommand = command
        launchArguments = agent.args
        launchEnvironment = agent.env
        if hasAttached, !projectPath.isEmpty, !status.isBusy { connect() }
    }

    private func apply(_ registry: ACPAgentRegistry, url: URL) {
        agents = registry.agents
        registryURL = url.path
        defaults.set(url.path, forKey: keys.registry)

        let launchable = registry.launchable
        let preferred = launchable.first { $0.name == selectedAgentName }
            ?? launchable.first
        if let preferred {
            selectedAgentName = preferred.name
            defaults.set(preferred.name, forKey: keys.agent)
            launchCommand = preferred.command
            launchArguments = preferred.args
            launchEnvironment = preferred.env
        }

        let managed = registry.agents.filter { !$0.isLaunchable }.map(\.name)
        registryMessage = managed.isEmpty
            ? nil
            : L("Host-managed agents cannot be launched by Adby: %@", managed.joined(separator: ", "))
    }

    // MARK: - Connection

    private func connectIfNeeded() {
        guard hasAttached, !projectPath.isEmpty, !status.isBusy, !isConnected else { return }
        connect()
    }

    func connect() {
        guard !status.isBusy else { return }
        disconnect()
        errorText = nil
        errorDetail = nil
        canRetryLastPrompt = false
        lastPromptBlocks = []
        restoreCachedCommands()
        sessionTitle = nil
        // Keep the previous transcript on screen until the new connection
        // reaches a session. A failed handshake must not blank the window.
        transcriptBackup = transcript
        usage = nil
        status = .connecting
        connectionTask = Task { [weak self] in
            await self?.performConnect()
        }
    }

    func disconnect() {
        connectionTask?.cancel()
        connectionTask = nil
        connectionID = UUID()
        supportsList = false
        supportsLoad = false
        supportsFork = false
        nextCursor = nil
        isLoadingSessions = false
        transcriptBackup = nil
        resetStreamingBuffer()
        if let client {
            self.client = nil
            Task { await client.close() }
        }
        status = .idle
        isPrompting = false
        isCancelling = false
        cancelWatchdog.cancel()
        cancelPendingPermissions()
        promptGeneration += 1
        sessionId = nil
        configOptions = []
        usage = nil
        agentName = ""
        protocolVersion = 0
        authMethod = nil
        authMethods = []
        supportsImages = false
        availableCommands = []
        sessionTitle = nil
        preferredModel = nil
        workspaceRoots = nil
    }

    /// A GUI launch inherits launchd's minimal PATH, so the agent's shell tool
    /// cannot find tools such as ripgrep. acp.json entries win, then the common
    /// tool directories are prepended the same way scripts and the terminal do.
    private func resolvedLaunchEnvironment() -> [String: String] {
        let workspace = workspaceEnvironment?(projectPath)
        var environment = workspace ?? ProcessInfo.processInfo.environment
        for (key, value) in launchEnvironment where workspace == nil || (!key.hasPrefix("ADBY_") && key != "ANDROID_SERIAL") {
            environment[key] = value
        }
        if workspace == nil || launchEnvironment["PATH"] != nil {
            environment["PATH"] = PageInspectorModel.augmentedPATH(environment: environment)
        }
        return environment
    }

    private func performConnect() async {
        guard let launchCommand else {
            fail(L("No launchable agent. Import an acp.json with a command entry."))
            return
        }
        if let selectedAgentName,
           let agent = agents.first(where: { $0.name == selectedAgentName }),
           !agent.isLaunchable {
            fail(L("This agent is managed by the host and cannot be launched by Adby."))
            return
        }

        let environment = resolvedLaunchEnvironment()
        let command = Self.expanded(launchCommand)
        let executable: URL
        if command.contains("/") {
            executable = URL(fileURLWithPath: command, relativeTo: URL(fileURLWithPath: projectPath, isDirectory: true))
        } else if let found = environment["PATH"]?.split(separator: ":").lazy
            .filter({ $0.hasPrefix("/") })
            .map({ URL(fileURLWithPath: String($0)).appendingPathComponent(command) })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            executable = found
        } else {
            fail(L("The selected agent's executable does not exist."))
            return
        }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            fail(L("The selected agent's executable does not exist."))
            return
        }
        let directory = projectPath.trimmingCharacters(in: .whitespaces)
        guard !directory.isEmpty else {
            fail(L("Choose a project in the main window first."))
            return
        }
        let cwd = URL(fileURLWithPath: Self.expanded(directory))
        guard FileManager.default.fileExists(atPath: cwd.path) else {
            fail(L("The project directory does not exist."))
            return
        }

        let roots = SessionWorkspaceRoots(fallback: cwd)
        workspaceRoots = roots
        let box = ACPWeakModelBox()
        box.model = self
        let generation = UUID()
        connectionID = generation
        let host = ACPHostRouter(
            permissionHandler: { request in
                let model = await MainActor.run { box.model }
                guard let model else { return request.rejection }
                return await model.decidePermission(request)
            },
            updateHandler: { update in
                await MainActor.run {
                    guard let model = box.model, model.connectionID == generation else { return }
                    model.handle(update)
                }
            },
            fileReadHandler: { request in
                try roots.reader(for: request.sessionId).read(request)
            },
            fileWriteHandler: { request in
                try roots.writer(for: request.sessionId).write(request)
            }
        )

        do {
            let client = try ACPAgentClient(
                launch: ACPLaunchConfiguration(
                    executableURL: executable,
                    arguments: launchArguments.isEmpty ? ["acp"] : launchArguments,
                    workingDirectory: cwd,
                    environment: environment
                ),
                host: host
            )
            self.client = client
            launchedSerial = environment["ANDROID_SERIAL"] ?? ""

            let initialized = try await client.start()
            if await stopIfCancelled(client) { return }
            guard initialized.protocolVersion == ACPProtocol.version else {
                throw ACPConnectionError.transport(L("Unsupported ACP version: %@", initialized.protocolVersion))
            }
            supportsLoad = initialized.agentCapabilities.supportsLoadSession
            supportsList = initialized.agentCapabilities.sessionCapabilities?.supportsList == true
            supportsFork = initialized.agentCapabilities.sessionCapabilities?.supportsFork == true
            agentName = initialized.agentInfo?.name ?? selectedAgentName ?? "ACP"
            protocolVersion = initialized.protocolVersion
            authMethods = initialized.authMethods ?? []
            authMethod = initialized.authMethods?.first?.name
            supportsImages = initialized.agentCapabilities.promptCapabilities?.image == true

            // Now that the agent answered, a clean transcript can accept any
            // replayed history from `session/load`.
            transcript.removeAll()
            let session = try await openInitialSession(
                client: client,
                cwd: cwd,
                capabilities: initialized.agentCapabilities
            )
            if await stopIfCancelled(client) { return }
            sessionId = session.sessionId
            configOptions = session.configChoices
            // Applies to restored sessions too: Adby auto-resumes the last
            // conversation on launch, and the user's configured model should be
            // the default there as well.
            configOptions = await applyPreferredModel(
                client: client,
                sessionId: session.sessionId,
                options: configOptions
            )
            sessionDirectory = cwd.path
            roots.register(session.sessionId, root: cwd)
            rememberSession(session.sessionId)
            transcriptBackup = nil
            status = .connected
        } catch {
            if Task.isCancelled, let client { await stopIfCancelled(client) } else {
                let presentation = Self.presentation(for: error, operation: .connecting)
                fail(presentation.message, detail: presentation.detail)
            }
        }
    }

    /// Relaunching Adby opens a fresh chat unless the user opted into
    /// resuming; an explicit resume is still available from the menu and the
    /// sessions sidebar.
    private func openInitialSession(
        client: ACPAgentClient,
        cwd: URL,
        capabilities: ACPAgentCapabilities
    ) async throws -> ACPSessionInfo {
        let resume = restoreLastSession || resumeNextConnection
        resumeNextConnection = false
        if resume,
           let saved = savedSession,
           saved.path == cwd.path,
           capabilities.supportsLoadSession {
            sessionId = saved.sessionId
            do {
                return try await client.loadSession(sessionId: saved.sessionId, cwd: cwd)
            } catch {
                sessionId = nil
            }
        }
        return try await client.newSession(cwd: cwd)
    }

    /// Whether a previous session is remembered for the current project.
    var hasSavedSession: Bool {
        guard let saved = savedSession, !projectPath.isEmpty else { return false }
        return saved.path == Self.expanded(projectPath)
    }

    /// Reopens the remembered session on demand (when auto-resume is off).
    func resumeSavedSession() {
        guard let saved = savedSession, saved.path == Self.expanded(projectPath) else { return }
        if sessionId != nil {
            openSession(saved.sessionId)
        } else {
            resumeNextConnection = true
            connect()
        }
    }

    /// New sessions start from the agent's default model. Reapply the model
    /// this app last used for the agent so a fresh chat starts where the user
    /// left off; unknown models stay with the agent's default.
    private func applyPreferredModel(
        client: ACPAgentClient,
        sessionId: String,
        options: [ACPSessionConfigOption]
    ) async -> [ACPSessionConfigOption] {
        let preferred = modelMemory.last(for: commandCacheKey)
        preferredModel = preferred
        guard let preferred,
              let option = options.first(where: { $0.category == "model" || $0.id == "model" }),
              option.currentValue != preferred,
              option.choices.contains(where: { $0.value == preferred }) else {
            return options
        }
        do {
            let updated = try await client.setSessionOption(
                sessionId: sessionId, configId: option.id, value: preferred
            )
            if !updated.isEmpty { return updated }
            return options.map {
                $0.id == option.id ? $0.withCurrentValue(preferred) : $0
            }
        } catch {
            return options
        }
    }

    private func rememberSession(_ id: String) {
        let path = sessionDirectory.isEmpty ? projectPath : sessionDirectory
        guard !path.isEmpty else { return }
        savedSession = SavedSession(path: Self.expanded(path), sessionId: id)
        if let data = try? JSONEncoder().encode(savedSession) {
            defaults.set(data, forKey: keys.lastSession)
        }
    }

    /// Closing the window while `initialize`/`session/new` are in flight must
    /// not leave a connected child process behind.
    private func stopIfCancelled(_ client: ACPAgentClient) async -> Bool {
        guard Task.isCancelled else { return false }
        connectionID = UUID()
        supportsList = false
        supportsLoad = false
        supportsFork = false
        nextCursor = nil
        isLoadingSessions = false
        if self.client === client { self.client = nil }
        transcriptBackup = nil
        status = .idle
        isPrompting = false
        isCancelling = false
        cancelWatchdog.cancel()
        promptGeneration += 1
        sessionId = nil
        configOptions = []
        await client.close()
        return true
    }

    private func fail(_ message: String, detail: String? = nil) {
        errorText = message
        errorDetail = detail
        canRetryLastPrompt = false
        // A failed reconnect must leave the last readable transcript visible.
        if let backup = transcriptBackup {
            transcript = backup
            transcriptBackup = nil
        }
        status = .idle
        isPrompting = false
        isCancelling = false
        cancelWatchdog.cancel()
        cancelPendingPermissions()
        promptGeneration += 1
        resetStreamingBuffer()
        connectionID = UUID()
        supportsList = false
        supportsLoad = false
        supportsFork = false
        nextCursor = nil
        isLoadingSessions = false
        connectionTask = nil
        if let client {
            self.client = nil
            Task { await client.close() }
        }
        sessionId = nil
        configOptions = []
        supportsImages = false
        availableCommands = []
        sessionTitle = nil
    }

    // MARK: - Session updates

    private func handle(_ update: ACPSessionUpdate) {
        guard isForkingSession || update.sessionId == sessionId else { return }
        switch update.kind {
        case "user_message_chunk":
            guard let text = update.messageText else { return }
            appendUserFromAgent(text)
        case "agent_message_chunk":
            guard let text = update.messageText else { return }
            enqueueAssistant(text)
        case "agent_thought_chunk":
            guard let text = update.messageText else { return }
            enqueueThought(text)
        case "tool_call", "tool_call_update":
            upsertTool(update.payload)
        case "plan":
            updatePlan(update.planEntries)
        case "available_commands_update":
            availableCommands = update.availableCommands
            // Remember for the next resume/reconnect: the agent only pushes
            // this after `session/new`.
            commandStore.save(update.availableCommands, for: commandCacheKey)
        case "current_mode_update":
            guard let mode = update.payload["currentModeId"]?.stringValue else { return }
            applyCurrentValue("mode", mode)
        case "config_option_update":
            let updated = ACPSessionConfigOption.parse(update.payload["configOptions"])
            if !updated.isEmpty { configOptions = updated }
        case "session_info_update":
            if let title = update.payload["title"]?.stringValue, !title.isEmpty {
                sessionTitle = title
            }
        case "usage_update":
            if let usage = update.usage {
                self.usage = Self.formatUsage(usage)
            }
        default:
            break
        }
    }

    /// `session/load` replays the user turns too. The composer already added the
    /// live prompt locally, so only append when it is not the row already shown.
    /// Internal: the review loop's tests replay a user row through this seam.
    func appendUserFromAgent(_ text: String) {
        flushAssistant()
        guard !text.isEmpty else { return }
        // Some agents re-emit the running prompt's user message mid-turn (for
        // example when resuming after an internal error). The row is already
        // shown from the local dispatch, so an identical echo of the active
        // prompt is dropped instead of duplicated after the agent's output.
        if text == activePromptUserText { return }
        if let last = transcript.last, last.kind == .user, last.text == text { return }
        transcript.append(Entry(kind: .user, text: text))
        trimTranscript()
    }

    /// Internal: the review loop's tests replay an agent reply through this
    /// seam, bypassing the streaming buffer.
    func appendAssistantFromAgent(_ text: String) {
        guard !text.isEmpty else { return }
        transcript.append(Entry(kind: .assistant, text: text))
        trimTranscript()
    }

    /// Internal: the review loop's tests replay a settled prompt's terminal
    /// state (stop reason and error banner) through this seam.
    func simulatePromptOutcome(stopReason: String?, errorText: String?) {
        lastPromptStopReason = stopReason
        self.errorText = errorText
    }

    /// Internal: the session store's tests replay a settled prompt through
    /// this seam (production bumps the counter in `finishPrompt`).
    func simulateCompletedPrompt() {
        completedPromptCount += 1
    }

    /// Internal: the review loop's tests replay a dispatched prompt's echo
    /// state through this seam (production sets it in `dispatchPrompt` and
    /// clears it in `finishPrompt`).
    func simulateActivePrompt(userText: String?) {
        activePromptUserText = userText
    }

    private func updatePlan(_ entries: [ACPPlanEntry]) {
        guard !entries.isEmpty else { return }
        flushAssistant()
        if let index = transcript.lastIndex(where: { $0.kind == .plan }) {
            transcript[index].planEntries = entries
        } else {
            transcript.append(Entry(kind: .plan, text: "", planEntries: entries))
        }
        trimTranscript()
    }

    static func formatUsage(_ usage: ACPUsage) -> String {
        var text = "\(usage.used) / \(usage.size) tokens"
        if let amount = usage.costAmount, let currency = usage.costCurrency {
            text += String(format: " · %.2f %@", amount, currency)
        }
        return text
    }

    private func append(_ kind: EntryKind, _ text: String, merge: Bool = true) {
        if kind != .assistant { flushAssistant() }
        if kind != .thought { flushThought() }
        if merge, kind == .assistant || kind == .thought,
           let last = transcript.last, last.kind == kind {
            transcript[transcript.count - 1].text += text
            trimTranscript()
            return
        }
        transcript.append(Entry(kind: kind, text: text))
        trimTranscript()
    }

    /// Coalesce assistant chunks so a long answer reparses markdown at ~20 Hz
    /// instead of once per token.
    private func enqueueAssistant(_ text: String) {
        pendingAssistant += text
        guard assistantFlushTask == nil else { return }
        assistantFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled, let self else { return }
            self.flushAssistant()
        }
    }

    private func flushAssistant() {
        assistantFlushTask?.cancel()
        assistantFlushTask = nil
        guard !pendingAssistant.isEmpty else { return }
        let text = pendingAssistant
        pendingAssistant = ""
        append(.assistant, text)
    }

    /// Coalesce thought chunks like assistant ones: a long reasoning stream
    /// republishes at ~20 Hz instead of once per token.
    private func enqueueThought(_ text: String) {
        pendingThought += text
        guard thoughtFlushTask == nil else { return }
        thoughtFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled, let self else { return }
            self.flushThought()
        }
    }

    private func flushThought() {
        thoughtFlushTask?.cancel()
        thoughtFlushTask = nil
        guard !pendingThought.isEmpty else { return }
        let text = pendingThought
        pendingThought = ""
        append(.thought, text)
    }

    private func resetStreamingBuffer() {
        assistantFlushTask?.cancel()
        assistantFlushTask = nil
        pendingAssistant = ""
        thoughtFlushTask?.cancel()
        thoughtFlushTask = nil
        pendingThought = ""
    }

    /// One row per tool call: later `tool_call_update`s advance the status and
    /// replace the streamed body instead of appending duplicate lines.
    private func upsertTool(_ payload: JSONValue) {
        guard let call = ACPToolCall(json: payload) else { return }
        flushAssistant()
        let label = toolLabel(call)
        let details = toolDetails(call)
        if let index = transcript.lastIndex(where: { $0.toolCallID == call.toolCallId }) {
            var entry = transcript[index]
            if payload["title"] != nil || payload["kind"] != nil {
                entry.toolTitle = call.title
            }
            entry.toolKind = call.kind
            if !call.status.isEmpty { entry.toolStatus = call.status }
            if let command = call.command { entry.toolCommand = command }
            if !details.isEmpty { entry.toolDetails = details }
            if !call.locations.isEmpty { entry.toolLocations = call.locations }
            let status = entry.toolStatus ?? ""
            entry.text = status.isEmpty ? label : "\(label) · \(status)"
            transcript[index] = entry
            return
        }
        var entry = Entry(kind: .tool,
                          text: call.status.isEmpty ? label : "\(label) · \(call.status)")
        entry.toolCallID = call.toolCallId
        entry.toolTitle = call.title
        entry.toolKind = call.kind
        entry.toolStatus = call.status
        entry.toolCommand = call.command
        entry.toolDetails = details
        entry.toolLocations = call.locations
        transcript.append(entry)
        trimTranscript()
    }

    private func toolDetails(_ call: ACPToolCall) -> [ToolDetail] {
        call.content.compactMap { content in
            switch content.kind {
            case .text:
                guard let text = content.text else { return nil }
                return Self.textDetail(text, callID: call.toolCallId)
            case .diff:
                guard let path = content.path else { return nil }
                return ToolDetail(kind: .diff, path: path,
                                  oldText: content.oldText, newText: content.newText)
            case .resource:
                guard let uri = content.resourceURI else { return nil }
                return ToolDetail(kind: .text, text: uri,
                                  path: content.resourceMimeType)
            case .unknown:
                return nil
            }
        }
    }

    /// A huge command output (logs can reach megabytes) never enters the
    /// layout whole: keep head and tail excerpts for the transcript and put
    /// the complete text in a temp file the row can open.
    static let toolDetailDisplayLimit = 96 * 1024
    static let toolDetailKeepBytes = 32 * 1024

    static func textDetail(_ text: String, callID: String) -> ToolDetail {
        let bytes = text.utf8.count
        guard bytes > toolDetailDisplayLimit else {
            return ToolDetail(kind: .text, text: text)
        }
        let head = String(decoding: text.utf8.prefix(toolDetailKeepBytes), as: UTF8.self)
        let tail = String(decoding: text.utf8.suffix(toolDetailKeepBytes), as: UTF8.self)
        return ToolDetail(
            kind: .text,
            text: head,
            tailText: tail,
            omittedBytes: bytes - 2 * toolDetailKeepBytes,
            fullLogURL: ToolOutputStore.persist(text, id: callID)
        )
    }

    private func toolLabel(_ call: ACPToolCall) -> String {
        guard let command = call.command else { return call.title }
        let firstLine = command.split(separator: "\n").first.map(String.init) ?? command
        let trimmed = firstLine.count > 90 ? String(firstLine.prefix(90)) + "…" : firstLine
        return trimmed.isEmpty ? call.title : "\(call.title) · \(trimmed)"
    }

    private func trimTranscript() {
        if transcript.count > 600 {
            transcript.removeFirst(transcript.count - 600)
        }
    }

    // MARK: - Attachments

    static let maxAttachments = 6
    static let attachmentByteLimit = 8 * 1024 * 1024

    func addFile(_ url: URL) {
        guard url.isFileURL else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        if size > 0, size <= Self.attachmentByteLimit, let data = try? Data(contentsOf: url),
           let normalized = Self.normalizedImageData(data) {
            appendImage(normalized, name: url.lastPathComponent)
            return
        }
        appendAttachment(Attachment(name: url.lastPathComponent, kind: .file(url)))
    }

    func addImage(_ data: Data, name: String = "Pasted image") {
        guard let normalized = Self.normalizedImageData(data) else {
            appendNotice(L("Unsupported image format."))
            return
        }
        appendImage(normalized, name: name)
    }

    /// Images and files pasted or dropped onto the composer.
    func ingest(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let item = item as? URL {
                        url = item
                    }
                    guard let url else { return }
                    Task { @MainActor in self.addFile(url) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in self.addImage(data) }
                }
            }
        }
    }

    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    private func appendImage(_ normalized: (data: Data, mimeType: String), name: String) {
        let display = (name as NSString).pathExtension.isEmpty
            ? "\(name).\(Self.extensionFor(normalized.mimeType))"
            : name
        appendAttachment(Attachment(
            name: display,
            kind: .image(data: normalized.data, mimeType: normalized.mimeType)
        ))
    }

    private func appendAttachment(_ attachment: Attachment) {
        guard attachments.count < Self.maxAttachments else {
            appendNotice(L("You can attach at most 6 items."))
            return
        }
        guard attachmentSize(attachment) <= Self.attachmentByteLimit else {
            appendNotice(L("Attachments are limited to 8 MB each."))
            return
        }
        attachments.append(attachment)
    }

    private func attachmentSize(_ attachment: Attachment) -> Int {
        switch attachment.kind {
        case .image(let data, _): return data.count
        case .file(let url):
            return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        }
    }

    private static func normalizedImageData(_ data: Data) -> (data: Data, mimeType: String)? {
        if let mime = imageMIME(data) { return (data, mime) }
        guard let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return (png, "image/png")
    }

    private static func imageMIME(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if bytes.count >= 12,
           Array(bytes[0..<4]) == [0x52, 0x49, 0x46, 0x46],
           Array(bytes[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return "image/webp" }
        return nil
    }

    private static func extensionFor(_ mimeType: String) -> String {
        switch mimeType {
        case "image/jpeg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        default: return "png"
        }
    }

    // MARK: - Actions

    func sendPrompt() {
        let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, !isPrompting, let client, let sessionID = sessionId else {
            if isPrompting, !text.isEmpty || !attachments.isEmpty {
                appendNotice(permissionPrompts.isEmpty
                    ? L("The agent is still working; wait for it to finish or stop it before sending.")
                    : L("Answer the agent's permission request first; your draft is kept."))
            }
            return
        }
        guard !text.isEmpty || !attachments.isEmpty else { return }
        guard supportsImages || !attachments.contains(where: { $0.isImage }) else {
            appendNotice(L("This Agent does not accept images. Remove them to send the draft."))
            return
        }
        let outgoing = attachments
        promptText = ""
        attachments.removeAll()
        clearError()

        var row = text
        if !outgoing.isEmpty {
            let names = outgoing.map(\.name).joined(separator: ", ")
            row += row.isEmpty ? "[\(names)]" : "\n[\(names)]"
        }
        append(.user, row, merge: false)

        let blocks = outgoing.map(\.block) + (text.isEmpty ? [] : [.text(text)])
        dispatchPrompt(blocks: blocks, client: client, sessionID: sessionID)
    }

    /// Re-sends the prompt that failed while keeping the current session.
    func retryLastPrompt() {
        guard isConnected, !isPrompting, !isCancelling,
              let client, let sessionID = sessionId,
              !lastPromptBlocks.isEmpty else { return }
        let blocks = lastPromptBlocks
        clearError()
        append(.system, L("Retrying the last prompt…"), merge: false)
        dispatchPrompt(blocks: blocks, client: client, sessionID: sessionID)
    }

    private func dispatchPrompt(blocks: [ACPContentBlock], client: ACPAgentClient, sessionID: String) {
        let generation = promptGeneration + 1
        promptGeneration = generation
        lastPromptBlocks = blocks
        isCancelling = false
        isPrompting = true
        // The user text of the prompt in flight, used to drop mid-turn echoes.
        activePromptUserText = blocks.compactMap {
            if case .text(let string) = $0 { return string } else { return nil }
        }.joined(separator: "\n")
        Task { [weak self] in
            do {
                let result = try await client.prompt(sessionId: sessionID, blocks: blocks)
                guard let self, self.promptGeneration == generation else { return }
                self.lastPromptStopReason = result.stopReason
                self.finishPrompt(stopReason: result.stopReason)
            } catch {
                guard let self, self.promptGeneration == generation else { return }
                self.lastPromptStopReason = nil
                self.present(error, operation: .sendingPrompt, canRetry: true)
                self.finishPrompt(stopReason: "error")
            }
        }
    }

    private func finishPrompt(stopReason: String?) {
        cancelWatchdog.cancel()
        isCancelling = false
        flushAssistant()
        flushThought()
        isPrompting = false
        activePromptUserText = nil
        // Stamp the outcome on the turn's user row so the derived turn keeps
        // its terminal state even after the error banner is dismissed.
        if let index = transcript.lastIndex(where: { $0.kind == .user }) {
            transcript[index].turnStopReason = stopReason
        }
        completedPromptCount += 1
    }

    /// Sends an app-authored prompt without touching the user's composer.
    /// Used by the visual review loop to run `/tap-check` after a fix.
    @discardableResult
    func sendAutomatedPrompt(_ text: String, review: URL? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, !isPrompting, !isCancelling,
              let client, let sessionID = sessionId, !trimmed.isEmpty else { return false }
        clearError()
        append(.user, trimmed, merge: false)
        var blocks: [ACPContentBlock] = [.text(trimmed)]
        if let review { blocks.append(.resourceLink(uri: review.absoluteString, name: "review.md")) }
        dispatchPrompt(blocks: blocks, client: client, sessionID: sessionID)
        return true
    }

    func advertisedCommand(prefix: String) -> ACPAvailableCommand? {
        availableCommands.first {
            $0.name.lowercased().hasPrefix(prefix.lowercased())
        }
    }

    func cancelPrompt() {
        guard isPrompting, !isCancelling, let client, let sessionID = sessionId else { return }
        isCancelling = true
        let generation = promptGeneration
        Task { [weak self] in
            do {
                try await client.cancel(sessionId: sessionID)
            } catch {
                guard let self, self.promptGeneration == generation, self.isPrompting else { return }
                self.isCancelling = false
                self.present(error, operation: .cancellingPrompt)
            }
        }
        cancelWatchdog.schedule(nanoseconds: cancelTimeoutNanoseconds) { [weak self] in
            guard let self,
                  self.promptGeneration == generation, self.isPrompting else { return }
            self.forceFinishPrompt()
        }
    }

    /// Some agents accept `session/cancel` but never answer the original prompt
    /// request. Release the composer without changing `sessionId`, so the next
    /// prompt continues the same conversation.
    private func forceFinishPrompt() {
        promptGeneration += 1
        cancelWatchdog.cancel()
        isCancelling = false
        flushAssistant()
        flushThought()
        isPrompting = false
        lastPromptStopReason = "cancelled"
        completedPromptCount += 1
        canRetryLastPrompt = false
        if let index = transcript.lastIndex(where: { $0.kind == .user }) {
            transcript[index].turnStopReason = "cancelled"
        }
        append(.system, L("Stop requested; the agent may still be finishing this turn."), merge: false)
    }

    /// Places app-generated content into the composer without sending it, so the
    /// user keeps the final say. Returns nil when no agent is connected.
    /// Filling never talks to the agent, so it also works while it is busy.
    func compose(text: String, attachments incoming: [Attachment]) -> ComposeOutcome? {
        guard isConnected else { return nil }
        var added = 0, skipped = 0, overLimit = false
        for attachment in incoming {
            guard attachments.count < Self.maxAttachments else {
                overLimit = true
                skipped += 1
                continue
            }
            guard attachmentSize(attachment) <= Self.attachmentByteLimit else {
                skipped += 1
                continue
            }
            attachments.append(attachment)
            added += 1
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            promptText = promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? trimmed
                : promptText + "\n\n" + trimmed
        }
        if overLimit { appendNotice(L("You can attach at most 6 items.")) }
        return ComposeOutcome(attachmentsAdded: added, attachmentsSkipped: skipped,
                              isBusy: isPrompting, overLimit: overLimit)
    }

    /// Local feedback for slash commands; never sent to the agent.
    func appendNotice(_ text: String) {
        append(.system, text, merge: false)
    }

    // MARK: - Sessions

    /// Starts a fresh session in `directory`. The agent process stays alive;
    /// only the session context changes. Used by the agent window's New Session
    /// and by design reviews that target another terminal tab.
    @discardableResult
    func startSession(in directory: URL) async -> Bool {
        guard let client else {
            showMessage(L("The agent is not connected."))
            return false
        }
        guard !isPrompting else {
            showMessage(L("Finish the current agent task before switching directories."))
            return false
        }
        let cwd = directory.standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: cwd.path) else {
            showMessage(L("The session directory does not exist."))
            return false
        }
        clearError()
        lastPromptBlocks = []
        let previousTranscript = transcript
        let previousSessionId = sessionId
        let previousConfig = configOptions
        resetStreamingBuffer()
        transcript.removeAll()
        sessionId = nil
        configOptions = []
        restoreCachedCommands()
        sessionTitle = nil
        do {
            let session = try await client.newSession(cwd: cwd)
            sessionId = session.sessionId
            configOptions = await applyPreferredModel(
                client: client,
                sessionId: session.sessionId,
                options: session.configChoices
            )
            sessionDirectory = cwd.path
            workspaceRoots?.register(session.sessionId, root: cwd)
            rememberSession(session.sessionId)
            return true
        } catch {
            // A rejected `session/new` must not leave the window blank and
            // without a session; restore the conversation that was on screen.
            transcript = previousTranscript
            sessionId = previousSessionId
            configOptions = previousConfig
            present(error, operation: .creatingSession)
            return false
        }
    }

    func newSession() {
        guard let cwd = sessionURL else { return }
        Task { _ = await startSession(in: cwd) }
    }

    /// Copies the current conversation into a new session and continues there.
    func forkCurrentSession() {
        guard let current = sessionId else { return }
        forkSession(current)
    }

    /// Forks any listed session; the window switches to the new copy.
    func forkSession(_ id: String) {
        guard supportsFork else { appendNotice(L("This Agent does not support session forks.")); return }
        guard let client, let cwd = sessionURL, !isPrompting else { return }
        clearError()
        lastPromptBlocks = []
        let previous = (transcript, sessionId, configOptions, sessionTitle, availableCommands)
        resetStreamingBuffer()
        transcript.removeAll()
        sessionTitle = nil
        restoreCachedCommands()
        isForkingSession = true
        Task {
            do {
                let session = try await client.forkSession(sessionId: id, cwd: cwd)
                self.sessionId = session.sessionId
                self.configOptions = session.configChoices
                self.sessionDirectory = cwd.path
                self.workspaceRoots?.register(session.sessionId, root: cwd)
                self.rememberSession(session.sessionId)
            } catch {
                self.transcript = previous.0
                self.sessionId = previous.1
                self.configOptions = previous.2
                self.sessionTitle = previous.3
                self.availableCommands = previous.4
                self.present(error, operation: .openingSession)
            }
            self.isForkingSession = false
        }
    }

    func openSession(_ id: String) {
        guard supportsLoad else { appendNotice(L("This Agent cannot load saved sessions.")); return }
        guard let client, let cwd = sessionURL, !isPrompting, id != sessionId else { return }
        clearError()
        lastPromptBlocks = []
        let previousTranscript = transcript
        let previousSessionId = sessionId
        let previousConfig = configOptions
        resetStreamingBuffer()
        transcript.removeAll()
        configOptions = []
        restoreCachedCommands()
        sessionTitle = nil
        sessionId = id
        Task {
            do {
                let session = try await client.loadSession(sessionId: id, cwd: cwd)
                self.sessionId = session.sessionId
                self.configOptions = session.configChoices
                self.workspaceRoots?.register(session.sessionId, root: cwd)
                self.rememberSession(session.sessionId)
            } catch {
                self.transcript = previousTranscript
                self.sessionId = previousSessionId
                self.configOptions = previousConfig
                self.present(error, operation: .openingSession)
            }
        }
    }

    func loadSessions(more: Bool = false) {
        guard supportsList else { appendNotice(L("This Agent does not list sessions.")); return }
        guard let client, let cwd = sessionURL, !isLoadingSessions else { return }
        let cursor = more ? nextCursor : nil
        let generation = connectionID
        isLoadingSessions = true
        Task {
            defer { if generation == connectionID { isLoadingSessions = false } }
            do {
                let result = try await client.listSessions(cwd: cwd, cursor: cursor)
                guard generation == connectionID else { return }
                var seen = Set<String>()
                sessions = ((more ? sessions : []) + ACPSessionSummary.parse(result))
                    .filter { seen.insert($0.sessionId).inserted }
                let next = result["nextCursor"]?.stringValue
                nextCursor = next != cursor && next?.isEmpty == false ? next : nil
            } catch {
                if generation == connectionID { present(error, operation: .loadingSessions) }
            }
        }
    }

    /// Shift+Tab: next advertised session mode, wrapping around.
    func cycleMode() {
        guard let option = modeOption,
              let current = option.currentValue,
              let index = option.choices.firstIndex(where: { $0.value == current }),
              !option.choices.isEmpty else { return }
        let next = option.choices[(index + 1) % option.choices.count]
        select(configId: option.id, value: next.value)
    }

    /// `/model <name>`: match a value or name fragment; without a fragment the
    /// window shows the picker instead.
    func selectModel(matching fragment: String) -> Bool {
        guard let option = modelOption, !fragment.isEmpty else { return false }
        let lowered = fragment.lowercased()
        let choice = option.choices.first {
            $0.value.lowercased() == lowered
                || $0.name.lowercased().contains(lowered)
                || $0.value.lowercased().contains(lowered)
        }
        guard let choice else { return false }
        select(configId: option.id, value: choice.value)
        return true
    }

    func select(configId: String, value: String) {
        guard let client, let sessionID = sessionId else { return }
        // Remember an explicit model pick for the next fresh chat. Mode picks
        // are per-session by design and stay unremembered.
        if configId == modelOption?.id ?? "model" {
            modelMemory.save(value, for: commandCacheKey)
        }
        applyCurrentValue(configId, value)
        Task {
            do {
                let updated = try await client.setSessionOption(
                    sessionId: sessionID, configId: configId, value: value
                )
                if !updated.isEmpty { self.configOptions = updated }
            } catch {
                self.present(error, operation: .switchingModel)
            }
        }
    }

    private func applyCurrentValue(_ configId: String, _ value: String) {
        configOptions = configOptions.map {
            $0.id == configId ? $0.withCurrentValue(value) : $0
        }
    }

    /// Called from the agent's `session/request_permission`. Returns immediately
    /// for a persisted "always allow" rule; otherwise publishes an inline card
    /// and suspends until the user answers.
    func decidePermission(_ request: ACPPermissionRequest) async -> ACPPermissionDecision {
        let call = request.toolCall.flatMap { ACPToolCall(json: $0) }
        let title = call?.title ?? L("Tool call")
        let kind = call?.kind ?? ""
        let project = permissionProjectKey
        let agent = selectedAgentName ?? agentName

        if permissionRules.match(project: project, agent: agent, title: title, kind: kind) != nil,
           let option = request.option(kind: ACPPermissionOption.allowAlways)
                        ?? request.option(kind: ACPPermissionOption.allowOnce) {
            return .selected(option.optionId)
        }

        let id = UUID()
        let prompt = PermissionPrompt(
            id: id,
            title: title,
            kind: kind,
            command: call?.command,
            details: call.map(toolDetails) ?? [],
            options: request.options,
            project: project,
            agent: agent,
            request: request
        )
        return await withCheckedContinuation { continuation in
            permissionWaiters[id] = continuation
            permissionPrompts.append(prompt)
            permissionTimers[id] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: permissionTimeoutNanoseconds)
                guard !Task.isCancelled else { return }
                self?.finishPermission(id: id, optionId: nil, remember: false,
                                       timedOut: true)
            }
        }
    }

    /// Inline card action. `remember` comes from "Always Allow".
    func resolvePermission(_ prompt: PermissionPrompt, optionId: String?, remember: Bool) {
        finishPermission(id: prompt.id, optionId: optionId, remember: remember)
    }

    /// Reject every card; used when disconnecting so the agent is not left
    /// waiting on a continuation that can never be answered.
    private func cancelPendingPermissions() {
        for prompt in permissionPrompts {
            finishPermission(id: prompt.id, optionId: nil, remember: false)
        }
    }

    private func finishPermission(id: UUID, optionId: String?, remember: Bool, timedOut: Bool = false) {
        guard let index = permissionPrompts.firstIndex(where: { $0.id == id }) else { return }
        let prompt = permissionPrompts.remove(at: index)
        permissionTimers[id]?.cancel()
        permissionTimers[id] = nil

        let decision: ACPPermissionDecision
        if let optionId {
            decision = .selected(optionId)
            if remember,
               let option = prompt.options.first(where: { $0.optionId == optionId }),
               option.kind != ACPPermissionOption.rejectOnce,
               option.kind != ACPPermissionOption.rejectAlways {
                permissionRules.add(ACPPermissionRule(
                    project: prompt.project,
                    agent: prompt.agent,
                    title: prompt.title,
                    kind: prompt.kind
                ))
                objectWillChange.send()
            }
        } else {
            decision = prompt.request.rejection
            if timedOut {
                appendNotice(L("Permission request expired and was rejected."))
            }
        }

        permissionWaiters.removeValue(forKey: id)?.resume(returning: decision)
    }

    private var permissionProjectKey: String {
        let path = projectPath.isEmpty ? sessionPath : projectPath
        guard !path.isEmpty else { return "" }
        return URL(fileURLWithPath: Self.expanded(path))
            .standardizedFileURL.resolvingSymlinksInPath().path
    }

    var permissionRuleCount: Int {
        permissionRules.rules.filter { $0.project == permissionProjectKey }.count
    }

    func clearPermissionRules() {
        permissionRules.removeAll(project: permissionProjectKey)
        objectWillChange.send()
    }

    // MARK: - Authentication

    /// The agent advertises `_meta.terminal-auth`, but it may rebrand the
    /// command. Translate it to the executable Adby actually launched, then
    /// verify by reconnecting.
    func startLogin() {
        guard !isLoggingIn, let invocation = loginInvocation() else {
            showMessage(L("No automatic login is available for this agent. Finish its login in a terminal, then reconnect."))
            return
        }
        clearError()
        isLoggingIn = true
        let environment = resolvedLaunchEnvironment()
        let cwd = sessionURL ?? URL(fileURLWithPath: NSHomeDirectory())
        Task.detached { [weak self] in
            let status = Self.runLogin(invocation: invocation, cwd: cwd, environment: environment)
            await MainActor.run {
                guard let self else { return }
                self.isLoggingIn = false
                if status == 0 {
                    self.connect()
                } else {
                    self.showMessage(L("Login did not complete. Run %@ in a terminal, then reconnect.",
                                       ([invocation.executableURL.lastPathComponent] + invocation.arguments)
                                           .joined(separator: " ")))
                }
            }
        }
    }

    var canLogin: Bool { !authMethods.isEmpty }

    var agentExecutableURL: URL? {
        launchCommand.map { URL(fileURLWithPath: Self.expanded($0)) }
    }

    /// What the command cache is keyed by: the agent executable, else its
    /// advertised name.
    private var commandCacheKey: String {
        agentExecutableURL?.path ?? agentName
    }

    /// Re-seeds `availableCommands` from the last advertisement so resuming a
    /// chat or reconnecting keeps the slash menu populated. A new session's
    /// `available_commands_update` refreshes the set.
    private func restoreCachedCommands() {
        availableCommands = commandStore.commands(for: commandCacheKey)
    }

    private func loginInvocation() -> ACPLaunchConfiguration? {
        let advertised = authMethods.compactMap(\.terminalAuth).first
        if let advertised {
            let advertisedURL = URL(fileURLWithPath: Self.expanded(advertised.command))
            let isBrandedPlaceholder = !FileManager.default.isExecutableFile(atPath: advertisedURL.path)
            if !isBrandedPlaceholder {
                return ACPLaunchConfiguration(executableURL: advertisedURL, arguments: advertised.args)
            }
            if let launchCommand {
                let args = advertised.args == ["auth", "login"] ? ["login"] : advertised.args
                return ACPLaunchConfiguration(executableURL: URL(fileURLWithPath: Self.expanded(launchCommand)),
                                              arguments: args)
            }
        }
        guard let launchCommand else { return nil }
        return ACPLaunchConfiguration(executableURL: URL(fileURLWithPath: Self.expanded(launchCommand)),
                                      arguments: ["login"])
    }

    private nonisolated static func runLogin(
        invocation: ACPLaunchConfiguration,
        cwd: URL,
        environment: [String: String]
    ) -> Int32 {
        let process = Process()
        process.executableURL = invocation.executableURL
        process.arguments = invocation.arguments
        process.currentDirectoryURL = cwd
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    // MARK: - Errors

    private func showMessage(_ message: String) {
        clearError()
        errorText = message
    }

    /// Human-readable summary plus the raw agent code/message. `operation`
    /// explains which request failed, so a bare "Internal error" is actionable.
    static func presentation(for error: Error, operation: AgentOperation) -> AgentErrorPresentation {
        if let rpc = error as? ACPRPCError {
            let detail = detailText(for: rpc)
            switch rpc.code {
            case -32000:
                return AgentErrorPresentation(
                    message: L("This agent needs a one-time sign-in. Finish its login in a terminal, then connect again."),
                    detail: detail
                )
            case -32603:
                return AgentErrorPresentation(
                    message: L("The agent hit an internal error while %@. The session is still open; retry or send a new prompt.", operation.label),
                    detail: detail
                )
            default:
                let raw = rpc.message.isEmpty ? L("Unknown ACP error") : rpc.message
                return AgentErrorPresentation(
                    message: L("The agent rejected the request while %@: %@", operation.label, raw),
                    detail: detail
                )
            }
        }
        if let acp = error as? ACPConnectionError {
            return AgentErrorPresentation(message: acp.message, detail: nil)
        }
        return AgentErrorPresentation(message: error.localizedDescription, detail: nil)
    }

    static func detailText(for rpc: ACPRPCError) -> String {
        var text = "[\(rpc.code)] \(rpc.message.isEmpty ? "Unknown ACP error" : rpc.message)"
        if let data = rpc.data,
           let encoded = try? JSONEncoder().encode(data),
           let json = String(data: encoded, encoding: .utf8) {
            text += "\n" + json
        }
        return text
    }

    private func present(_ error: Error, operation: AgentOperation, canRetry: Bool = false) {
        let presentation = Self.presentation(for: error, operation: operation)
        errorText = presentation.message
        errorDetail = presentation.detail
        canRetryLastPrompt = canRetry && !lastPromptBlocks.isEmpty
    }

    private func clearError() {
        errorText = nil
        errorDetail = nil
        canRetryLastPrompt = false
    }

    func dismissError() {
        clearError()
    }

    var errorCopyText: String {
        guard let errorText else { return "" }
        guard let errorDetail, !errorDetail.isEmpty else { return errorText }
        return errorText + "\n" + errorDetail
    }

    private static func expanded(_ path: String) -> String {
        path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path
    }
}

/// One-shot main-actor timer used by the cancel watchdog. Extracted so the
/// timeout path can be tested without launching an agent process.
@MainActor
final class CancelWatchdog {
    private var task: Task<Void, Never>?

    func schedule(nanoseconds: UInt64, fire: @escaping @MainActor () -> Void) {
        cancel()
        task = Task {
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            fire()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// Session-scoped workspace roots. A write request that arrives late must be
/// checked against the directory of the session that issued it, not a newer one.
private final class SessionWorkspaceRoots: @unchecked Sendable {
    private let lock = NSLock()
    private var roots: [String: URL] = [:]
    private let fallback: URL

    init(fallback: URL) {
        self.fallback = fallback.standardizedFileURL.resolvingSymlinksInPath()
    }

    func register(_ sessionId: String, root: URL) {
        lock.lock()
        roots[sessionId] = root.standardizedFileURL.resolvingSymlinksInPath()
        lock.unlock()
    }

    func writer(for sessionId: String) -> ACPWorkspaceFileWriter {
        lock.lock()
        let root = roots[sessionId] ?? fallback
        lock.unlock()
        return ACPWorkspaceFileWriter(root: root)
    }

    func reader(for sessionId: String) -> ACPWorkspaceFileReader {
        lock.lock()
        let root = roots[sessionId] ?? fallback
        lock.unlock()
        return ACPWorkspaceFileReader(root: root)
    }
}

/// Breaks the model → client → host → model retain cycle for the permission callback.
private final class ACPWeakModelBox: @unchecked Sendable {
    weak var model: ACPConnectionModel?
}
#endif
