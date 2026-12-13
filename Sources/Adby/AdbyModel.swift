#if os(macOS)
import Foundation
import AppKit
import SwiftUI
import AdbyCore

/// Where a script should run for a checkout. The toolbar project can be a module
/// inside the repository, so a linked worktree runs in the matching module
/// directory when it exists and falls back to the worktree root otherwise.
struct BuildLocation: Equatable, Sendable {
    let root: String
    let directory: String
    let branch: String?
    let isWorktree: Bool
    let missingModule: Bool
}

/// A device binding the user just changed. `checkoutPath` is canonical, so the
/// window can update the matching live shells in place.
struct DeviceBindingChange: Equatable, Sendable {
    let checkoutPath: String
    let serial: String
}

struct TaskRun: Identifiable, Equatable, Sendable {
    let id: UUID
    let actionID: String
    let actionTitle: String
    let branch: String
    let root: String
    let directory: String
    let deviceSerial: String
    let deviceName: String
    let startedAt: Date
}

struct TaskResult: Identifiable, Equatable, Sendable {
    let id: UUID
    let actionID: String
    let actionTitle: String
    let branch: String
    let root: String
    let directory: String
    let deviceSerial: String
    let deviceName: String
    let succeeded: Bool
    let exitDescription: String
    let elapsed: String
}

@MainActor
final class AdbyModel: ObservableObject {
    let inspector: PageInspectorModel
    private var switchingProject = false
    private var openingInspector = false
    private let defaults: UserDefaults
    private let monitorsDevices: Bool
    private var reviewStartup: Task<Bool, Never>?
    /// Set by the window so keyboard shortcuts build the checkout the user is
    /// looking at, not always the primary one.
    var activeCheckoutProvider: (() -> CheckoutContext?)?
    /// Mirrors the active checkout for windows that cannot reach the terminal
    /// workspace (the agent console warns when its session sits elsewhere).
    @Published private(set) var activeCheckoutPath = ""
    @Published private(set) var activeCheckoutIsPrimary = true
    @Published private(set) var devices: [ConnectedDevice] = []
    /// Device bound to the active checkout. Every checkout keeps its own binding,
    /// so two worktrees can build, log and mirror different devices at once.
    @Published private(set) var selectedSerial: String
    /// Emitted only when the user binds another device, so live shells can update
    /// their environment without a restart.
    @Published private(set) var deviceBindingChange: DeviceBindingChange?
    var selectedDeviceReady: Bool { isDeviceReady(selectedSerial) }
    @Published private(set) var projectPath: String
    /// True when the restored or selected folder is not inside a Git work tree.
    /// The app still opens it for inspection, but terminals/worktrees require Git.
    @Published private(set) var projectNeedsGit = false
    @Published private(set) var projectRepositoryRoot = ""
    var projectIsRepositorySubfolder: Bool {
        guard !projectPath.isEmpty, !projectRepositoryRoot.isEmpty else { return false }
        return GitWorktrees.canonical(projectPath) != GitWorktrees.canonical(projectRepositoryRoot)
    }
    @Published private(set) var config: ProjectConfig = .fallback
    @Published private(set) var configMessage = ""
    /// Routine config messages stay in the tooltip; only parse failures earn
    /// status-bar space.
    var configHasError: Bool {
        if case .failed = configStatus { return true }
        return false
    }
    @Published private(set) var logEntries: [LogcatEntry] = []
    @Published private(set) var droppedLogLines = 0
    @Published var logcatBufferLimit: Int {
        didSet {
            if ![2_000, 10_000, 50_000].contains(logcatBufferLimit) { logcatBufferLimit = 10_000; return }
            defaults.set(logcatBufferLimit, forKey: "adby.logcatBufferLimit")
            if logEntries.count > logcatBufferLimit { logEntries = Array(logEntries.suffix(logcatBufferLimit)) }
        }
    }
    @Published private(set) var logcatCompletionPackages: [String] = []
    @Published private(set) var logcatCompletionProcesses: [String] = []
    /// Device-wide fallback vocabulary from the most recent 2,000 lines. The
    /// query editor prefers the rows currently on screen and only falls back to
    /// this when the visible window has no matching values.
    @Published private(set) var logcatCompletionVocabulary = LogcatCompletionVocabulary.empty
    /// Monotonic; never reset, so the view can diff it across clears.
    @Published private(set) var receivedLogLines = 0
    @Published private(set) var console = ""
    @Published private(set) var installedApps: [InstalledApp] = []
    @Published private(set) var appProcesses: [AppProcess] = []
    @Published var selectedPackageName = ""
    /// The project's own app: `package` from the config, else the app module's `applicationId`.
    @Published private(set) var projectPackageName = ""
    @Published private(set) var packageMessage = L("Select a device to scan for debuggable apps")
    @Published private(set) var isRefreshingPackages = false
    @Published private(set) var isLogcatRunning = false
    let mirror = MirrorSession()
    @Published private(set) var isMirrorRunning = false
    @Published private(set) var isMirrorLaunching = false
    /// The mirror column on the right of the main window; showing it starts the session.
    @Published private(set) var mirrorVisible = false
    /// The mirror column shows the lossless screenshot and inspector instead of live video.
    @Published private(set) var isInspecting = false
    @Published private(set) var runningActionID: String?
    /// Snapshot of where and on which device the running task was started.
    @Published private(set) var activeTask: TaskRun?
    /// Kept after completion so the task bar can still show the result and
    /// open the transcript after the user switched worktree or device.
    @Published private(set) var lastTaskResult: TaskResult?
    var hasTaskFeedback: Bool { activeTask != nil || lastTaskResult != nil }
    @Published var isCapturingScreenshot = false
    @Published var lastScreenshot: Screenshot?
    @Published var screenshotError: String?
    @Published private(set) var deviceMessage = L("Detecting ADB devices…")
    /// Saved base rules; persisted as JSON and recompiled on every edit.
    @Published var logcatRules: LogcatRuleSet {
        didSet {
            compiledLogcatRules = logcatRules.compile()
            if let data = try? JSONEncoder().encode(logcatRules) {
                defaults.set(data, forKey: Self.logcatRulesKey)
            }
        }
    }
    @Published private(set) var compiledLogcatRules: LogcatRuleSet.Compiled
    private static let logcatRulesKey = "adby.logcatRules"

    private var deviceMonitor: Process?
    private var deviceReconnectTask: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?
    private var isShuttingDown = false
    private var mayAutoSelectOnLaunch: Bool
    private var deviceRefreshInFlight = false
    private var deviceRefreshPending = false
    private var pendingResumeLogcat = false
    private var pendingResumeMirror = false
    private var activeActionRequiresDevice = false
    private var actionDeviceSerial = ""
    private var inventoryEpoch = 0
    /// Inputs of the derived status messages, kept so `languageDidChange` can rebuild them.
    private var hasDeviceSnapshot = false
    private var deviceSnapshotError: String?
    private var configStatus: ConfigStatus?
    private var packageStatus: PackageStatus = .needsDevice
    private var deviceFallbackTimer: Timer?

    private var logProcess: Process?
    private var scriptProcess: Process?
    private var logStreamBuffer: LogcatStreamBuffer?
    private var logFlushTimer: Timer?
    private var lastProcessRefresh = Date.distantPast
    private var processRefreshInFlight = false
    private var allInstalledPackages: [InstalledApp] = []
    private var deviceProcesses: [AppProcess] = []
    private var logcatMetadata = LogcatDeviceMetadataIndex()
    private var observedAppProcesses: [AppProcess]?

    let log = DiagnosticLog.shared
    private var lastLoggedDeviceError: String?
    private var logcatSessionStart = Date()
    private var logcatSessionReceived = 0
    private var logcatSessionDropped = 0
    private var unloggedDroppedLines = 0
    private var lastDropLog = Date.distantPast
    private var scriptTranscript: DiagnosticLog.Transcript?
    private var scriptStartedAt = Date()

    init(reviewRepository: ReviewRepository = ReviewRepository(), defaults: UserDefaults = .standard,
         monitorsDevices: Bool = true) {
        self.defaults = defaults
        self.monitorsDevices = monitorsDevices
        inspector = PageInspectorModel(repository: reviewRepository)
        let restoredProjectPath = defaults.string(forKey: "adby.projectPath") ?? ""
        projectPath = restoredProjectPath
        selectedSerial = defaults.string(forKey: Self.devicePreferenceKey(Self.canonicalCheckoutPath(restoredProjectPath)))
            ?? defaults.string(forKey: "adby.selectedSerial") ?? ""
        logcatBufferLimit = defaults.object(forKey: "adby.logcatBufferLimit") as? Int ?? 10_000
        mayAutoSelectOnLaunch = defaults.object(forKey: "adby.selectedSerial") == nil
        let rules = defaults.data(forKey: Self.logcatRulesKey)
            .flatMap { try? JSONDecoder().decode(LogcatRuleSet.self, from: $0) } ?? .samples
        logcatRules = rules
        compiledLogcatRules = rules.compile()
        reviewStartup = Task { @MainActor in await inspector.openReviewProject(projectPath) }
        mirror.onStateChange = { [weak self] in self?.mirrorStateChanged() }
        mirror.onUnexpectedEnd = { [weak self] message in
            self?.appendConsole(L("[Mirror] %@", message) + "\n")
        }
        inspector.onExitInspectMode = { [weak self] in
            guard let self else { return }
            Task { await self.exitInspectMode() }
        }
        log.info("app", "Restored state: project \(projectPath.isEmpty ? "none" : projectPath) · device \(selectedSerial.isEmpty ? "none" : selectedSerial) · Base Rules \(rules.rules.count) (\(rules.isEnabled ? "enabled" : "disabled"))")
        if !projectPath.isEmpty {
            let root = GitWorktrees.repositoryRoot(for: projectPath)
            projectNeedsGit = root == nil
            projectRepositoryRoot = root ?? ""
            if projectNeedsGit {
                log.warning("project", "Restored project is not a Git repository: terminals/worktrees unavailable")
            } else if projectIsRepositorySubfolder {
                log.warning("project", "Restored project is inside repository \(projectRepositoryRoot); Git features use that root")
            }
            loadConfig()
        }
        guard monitorsDevices else { return }
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
            DiagnosticLog.shared.flush()
        }
        startDeviceMonitoring()
        refreshDevices()
        deviceFallbackTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isShuttingDown else { return }
                if self.deviceMonitor == nil { self.startDeviceMonitoring() }
                self.refreshDevices()
            }
        }
    }

    // MARK: Device bindings

    private static func devicePreferenceKey(_ path: String) -> String { "adby.device.\(path)" }

    private static func canonicalCheckoutPath(_ path: String) -> String {
        GitWorktrees.canonical(path) ?? path.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The checkout whose device the toolbar, Logcat, mirror and device-bound
    /// actions follow: the active terminal's checkout, else the toolbar project.
    private var deviceScopePath: String {
        Self.canonicalCheckoutPath(activeCheckoutPath.isEmpty ? projectPath : activeCheckoutPath)
    }

    /// Device bound to a checkout. Linked worktrees inherit the primary
    /// checkout's device until the user picks one for them.
    func deviceSerial(for checkoutPath: String?) -> String {
        let path = Self.canonicalCheckoutPath(checkoutPath ?? "")
        guard !path.isEmpty else { return selectedSerial }
        if let saved = defaults.string(forKey: Self.devicePreferenceKey(path)) { return saved }
        let primary = Self.canonicalCheckoutPath(projectPath)
        guard !primary.isEmpty, path != primary else {
            return defaults.string(forKey: "adby.selectedSerial") ?? selectedSerial
        }
        if let saved = defaults.string(forKey: Self.devicePreferenceKey(primary)) { return saved }
        return defaults.string(forKey: "adby.selectedSerial") ?? selectedSerial
    }

    func isDeviceReady(_ serial: String) -> Bool {
        !serial.isEmpty && devices.contains { $0.serial == serial && $0.ready }
    }

    private func storeDeviceBinding(_ serial: String, for checkoutPath: String) {
        let path = Self.canonicalCheckoutPath(checkoutPath)
        guard !path.isEmpty else {
            defaults.set(serial, forKey: "adby.selectedSerial")
            return
        }
        defaults.set(serial, forKey: Self.devicePreferenceKey(path))
        // Keep the pre-worktree preference in sync for the primary checkout.
        if path == Self.canonicalCheckoutPath(projectPath) {
            defaults.set(serial, forKey: "adby.selectedSerial")
        }
    }

    /// Switches the active device and retargets the device-bound panels. Live
    /// shells are updated separately by the window; they are never restarted.
    private func applyActiveDevice(_ serial: String) {
        guard selectedSerial != serial else { return }
        let previous = selectedSerial
        selectedSerial = serial
        log.info("device", "Active checkout device: \(previous.isEmpty ? "none" : previous) → \(serial.isEmpty ? "none" : serial) · scope \(deviceScopePath)")
        guard monitorsDevices else { return }
        let resumeLogcat = isLogcatRunning
        let resumeMirror = mirrorVisible
        pendingResumeLogcat = false
        pendingResumeMirror = false
        stopLogcat()
        stopMirror()
        inventoryEpoch += 1
        appProcesses = []
        installedApps = []
        allInstalledPackages = []
        deviceProcesses = []
        observedAppProcesses = nil
        logcatMetadata = LogcatDeviceMetadataIndex()
        logcatCompletionPackages = []
        logcatCompletionProcesses = []
        logcatCompletionVocabulary = .empty
        isRefreshingPackages = false
        if serial.isEmpty {
            setPackageStatus(.noDevice)
        } else if isDeviceReady(serial) {
            refreshPackages()
            refreshProcesses(force: true)
            if resumeLogcat { startLogcat() }
            if resumeMirror { startMirror() }
        } else {
            // Resume device-bound sessions when this checkout's device appears.
            pendingResumeLogcat = resumeLogcat
            pendingResumeMirror = resumeMirror
            setPackageStatus(.deviceOffline)
        }
        deviceMessage = deviceStatusMessage()
    }

    private func processEnvironment(projectDirectory: String? = nil,
                                    worktreeRoot: String? = nil,
                                    branch: String? = nil,
                                    serial: String? = nil) -> [String: String] {
        let deviceSerial = serial ?? selectedSerial
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = PageInspectorModel.augmentedPATH(environment: env)
        env["ADBY_DEVICE_SERIAL"] = deviceSerial
        // Generic adb invocations inside scripts must never pick another device.
        if isDeviceReady(deviceSerial) { env["ANDROID_SERIAL"] = deviceSerial }
        else { env.removeValue(forKey: "ANDROID_SERIAL") }
        env["ADBY_PACKAGE"] = selectedPackageName
        let directory = projectDirectory?.isEmpty == false ? projectDirectory! : projectPath
        env["ADBY_PROJECT_DIR"] = directory
        env["ADBY_MAIN_PROJECT_DIR"] = projectPath
        if let worktreeRoot, !worktreeRoot.isEmpty { env["ADBY_WORKTREE_ROOT"] = worktreeRoot } else { env.removeValue(forKey: "ADBY_WORKTREE_ROOT") }
        if let branch, !branch.isEmpty { env["ADBY_GIT_BRANCH"] = branch } else { env.removeValue(forKey: "ADBY_GIT_BRANCH") }
        return env
    }

    /// Environment for the embedded shell: same PATH and device variables as scripts.
    func terminalEnvironment() -> [String: String] { processEnvironment() }

    /// A terminal tab is bound to one checkout. `ADBY_PROJECT_DIR` points at
    /// that checkout, while `ADBY_MAIN_PROJECT_DIR` keeps the toolbar project
    /// available to prompts, scripts and agents.
    func terminalEnvironment(for context: CheckoutContext) -> [String: String] {
        guard !context.path.isEmpty else { return processEnvironment() }
        var env = processEnvironment(projectDirectory: context.path, worktreeRoot: context.path,
                                     branch: context.branch,
                                     serial: deviceSerial(for: context.path))
        env["ADBY_WORKTREE"] = context.isPrimary ? "0" : "1"
        return env
    }

    /// Resolve the script directory for a checkout. The primary checkout keeps
    /// the toolbar project (which can be a module); a linked worktree uses the
    /// same module directory inside that worktree when it exists.
    func buildLocation(for context: CheckoutContext?) -> BuildLocation {
        let repository = projectRepositoryRoot.isEmpty ? projectPath : projectRepositoryRoot
        guard let context, !context.path.isEmpty else {
            return BuildLocation(root: repository, directory: projectPath, branch: nil,
                                 isWorktree: false, missingModule: false)
        }
        if context.isPrimary {
            return BuildLocation(root: repository, directory: projectPath, branch: context.branch,
                                 isWorktree: false, missingModule: false)
        }
        let root = context.path
        guard !projectRepositoryRoot.isEmpty,
              let repo = GitWorktrees.canonical(projectRepositoryRoot),
              let project = GitWorktrees.canonical(projectPath),
              project != repo, project.hasPrefix(repo + "/") else {
            return BuildLocation(root: root, directory: root, branch: context.branch,
                                 isWorktree: true, missingModule: false)
        }
        let relative = project.dropFirst(repo.count + 1)
        let candidate = root + "/" + relative
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory)
        return BuildLocation(root: root, directory: exists && isDirectory.boolValue ? candidate : root,
                             branch: context.branch, isWorktree: true, missingModule: !(exists && isDirectory.boolValue))
    }

    /// Short, recognizable device name. Serial tails disambiguate identical models.
    func deviceDisplayName(_ serial: String) -> String {
        guard !serial.isEmpty else { return L("No Device") }
        guard let device = devices.first(where: { $0.serial == serial }) else { return serial }
        let name = device.model.isEmpty ? serial : device.model
        let duplicates = devices.filter { ($0.model.isEmpty ? $0.serial : $0.model) == name }
        return duplicates.count > 1 ? "\(name) · \(serial.suffix(4))" : name
    }

    /// For small command responses only: device lists and PID checks.
    /// `quiet` is for polling commands: they are logged only when they fail or are slow.
    private nonisolated static func capture(_ command: String, arguments: [String], environment: [String: String], quiet: Bool = false) -> (Int32, String) {
        let start = Date()
        let result = runCapture(command, arguments: arguments, environment: environment)
        let elapsed = Date().timeIntervalSince(start)
        let line = DiagnosticLog.commandLine(command, arguments)
        let summary = "$ \(line) → exit \(result.0) · \(DiagnosticLog.duration(since: start)) · \(result.1.utf8.count) B"
        if result.0 != 0 {
            DiagnosticLog.shared.warning("cmd", summary + "\n" + DiagnosticLog.excerpt(result.1))
        } else if elapsed > 5 {
            DiagnosticLog.shared.warning("cmd", summary + " (slow)")
        } else if !quiet {
            DiagnosticLog.shared.debug("cmd", summary)
        }
        return result
    }

    private nonisolated static func runCapture(_ command: String, arguments: [String], environment: [String: String]) -> (Int32, String) {
        let result = CommandRunner.run(command, arguments, environment: environment, timeout: 30)
        if result.0 == -1 {
            return (-1, L("Failed to start %@: %@", command, String(decoding: result.1, as: UTF8.self)))
        }
        return (result.0, String(decoding: result.1, as: UTF8.self))
    }

    /// ADB's built-in event stream notifies when a transport is added,
    /// removed or changes state. We treat the stream as an invalidation signal
    /// and read a fresh snapshot, avoiding assumptions about its text framing.
    private func startDeviceMonitoring() {
        guard !isShuttingDown, deviceMonitor == nil else { return }
        guard PageInspectorModel.findExecutable("adb", environment: processEnvironment()) != nil else { return }
        let monitor = makeProcess(command: "adb", arguments: ["track-devices", "-l"])
        let output = Pipe()
        let errors = Pipe()
        monitor.standardOutput = output
        monitor.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil; return }
            Task { @MainActor [weak self] in self?.refreshDevices() }
        }
        errors.fileHandleForReading.readabilityHandler = { file in
            if file.availableData.isEmpty { file.readabilityHandler = nil }
        }
        monitor.terminationHandler = { [weak self] p in
            Task { @MainActor [weak self] in
                guard let self, !self.isShuttingDown, self.deviceMonitor === p else { return }
                self.log.warning("device", "adb track-devices exited (\(Self.describeExit(p))); reconnecting in 2 s")
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                self.deviceMonitor = nil
                self.deviceMessage = L("ADB device monitor disconnected; reconnecting…")
                self.refreshDevices()
                self.deviceReconnectTask?.cancel()
                self.deviceReconnectTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                    catch { return }
                    self?.startDeviceMonitoring()
                }
            }
        }
        do {
            try ProcessSupervisor.shared.start(monitor)
            deviceMonitor = monitor
            log.info("device", "adb track-devices monitor started · pid \(monitor.processIdentifier)")
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            deviceMessage = L("Failed to start the ADB device monitor; polling instead: %@", error.localizedDescription)
            log.error("device", "adb track-devices failed to start: \(error.localizedDescription)")
            // The fallback timer continues to work even when monitoring fails.
        }
    }

    func refreshDevices() {
        guard !isShuttingDown else { return }
        if deviceRefreshInFlight {
            deviceRefreshPending = true
            return
        }
        deviceRefreshInFlight = true
        let env = processEnvironment()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (code, output) = Self.capture("adb", arguments: ["devices", "-l"], environment: env, quiet: true)
            let parsed = code == 0 ? DeviceParser.parse(output) : []
            Task { @MainActor [weak self] in
                guard let self, !self.isShuttingDown else { return }
                self.deviceRefreshInFlight = false
                if self.deviceRefreshPending {
                    self.deviceRefreshPending = false
                    self.refreshDevices()
                    return
                }
                self.applyDeviceSnapshot(parsed, error: code == 0 ? nil : output)
            }
        }
    }

    private func applyDeviceSnapshot(_ snapshot: [ConnectedDevice], error: String?) {
        let transition = DeviceSelectionTransition.resolve(
            selection: selectedSerial, before: devices, after: snapshot,
            autoSelectIfEmpty: mayAutoSelectOnLaunch)
        if snapshot != devices {
            let list = snapshot.map { "\($0.serial)(\($0.state), \($0.model))" }.joined(separator: ", ")
            log.info("device", "Device list changed: " + (list.isEmpty ? "no devices" : list))
        }
        if error != lastLoggedDeviceError {
            if let error { log.error("device", "adb devices failed: \(DiagnosticLog.excerpt(error))") }
            else if lastLoggedDeviceError != nil { log.info("device", "adb devices recovered") }
            lastLoggedDeviceError = error
        }
        devices = snapshot
        // The running task keeps its own target. Switching the picker is
        // allowed; only losing the task's device stops it.
        if runningActionID != nil, activeActionRequiresDevice, !actionDeviceSerial.isEmpty,
           !snapshot.contains(where: { $0.serial == actionDeviceSerial && $0.ready }) {
            appendConsole(L("[Device] %@ disconnected; stopping the device script (child processes may still need checking).", actionDeviceSerial) + "\n")
            log.warning("device", "Task device \(actionDeviceSerial) disconnected; stopping \(runningActionID ?? "script")")
            cancelAction()
        }
        if transition.selectionChanged {
            log.info("device", "Auto-selected device: \(selectedSerial.isEmpty ? "none" : selectedSerial) → \(transition.serial.isEmpty ? "none" : transition.serial)")
            mayAutoSelectOnLaunch = false
            storeDeviceBinding(transition.serial, for: deviceScopePath)
            applyActiveDevice(transition.serial)
            if !transition.serial.isEmpty {
                deviceBindingChange = DeviceBindingChange(checkoutPath: deviceScopePath, serial: transition.serial)
            }
        }
        if transition.disconnected {
            log.warning("device", "Target device \(selectedSerial) disconnected · Logcat \(isLogcatRunning ? "running" : "not running") · mirror \(isMirrorRunning ? "running" : "not running") · script \(runningActionID ?? "none")")
            // Remember only sessions that were active when the connection was lost.
            pendingResumeLogcat = isLogcatRunning
            // The session may already have failed on its own when the cable came out.
            pendingResumeMirror = mirrorVisible
            stopLogcat()
            stopMirror()
            appProcesses = []
            installedApps = []
            allInstalledPackages = []
            deviceProcesses = []
            observedAppProcesses = nil
            logcatMetadata = LogcatDeviceMetadataIndex()
            logcatCompletionPackages = []
            logcatCompletionProcesses = []
            logcatCompletionVocabulary = .empty
            isRefreshingPackages = false
            setPackageStatus(.deviceOffline)
            inventoryEpoch += 1
            if runningActionID != nil && activeActionRequiresDevice && actionDeviceSerial == selectedSerial {
                appendConsole(L("[Device] %@ disconnected; stopping the device script (child processes may still need checking).", selectedSerial) + "\n")
                cancelAction()
            }
            appendConsole(L("[Device] %@ disconnected; keeping the selected device and existing logs, without switching to another device.", selectedSerial) + "\n")
        }
        if transition.reconnected {
            log.info("device", "Target device \(selectedSerial) reconnected; resume Logcat=\(pendingResumeLogcat) mirror=\(pendingResumeMirror)")
            inventoryEpoch += 1
            appendConsole(L("[Device] %@ connected; refreshing processes and packages.", selectedSerial) + "\n")
            refreshPackages()
            refreshProcesses(force: true)
            if pendingResumeLogcat { pendingResumeLogcat = false; startLogcat() }
            if pendingResumeMirror { pendingResumeMirror = false; startMirror() }
        }
        hasDeviceSnapshot = true
        deviceSnapshotError = error
        deviceMessage = deviceStatusMessage()
    }

    /// Status line for the latest `adb devices` snapshot and the current selection.
    private func deviceStatusMessage() -> String {
        if let error = deviceSnapshotError {
            if PageInspectorModel.findExecutable("adb", environment: processEnvironment()) == nil {
                return L("adb not found; install it with: brew install --cask android-platform-tools")
            }
            return L("ADB unavailable: %@", String(error.prefix(130)))
        } else if selectedSerial.isEmpty {
            return L("No online devices; waiting for a USB or Wi-Fi ADB connection")
        } else if !selectedDeviceReady {
            let state = devices.first { $0.serial == selectedSerial }?.state ?? "disconnected"
            return L("Target device %@ is %@; waiting for it to come back, or switch manually", selectedSerial, state)
        } else {
            return L("Connected: %@ · %@ online devices", selectedSerial, devices.filter(\.ready).count)
        }
    }

    func chooseDevice(_ serial: String) {
        let scope = deviceScopePath
        let previous = deviceSerial(for: scope)
        guard previous != serial else { return }
        guard serial.isEmpty || isDeviceReady(serial) else {
            deviceMessage = L("Target device unavailable; choose an online device")
            log.warning("device", "Refused to switch to \(serial): device not online")
            return
        }
        log.info("device", "Bound device for \(scope.isEmpty ? "project" : scope): \(previous.isEmpty ? "none" : previous) → \(serial.isEmpty ? "none" : serial)")
        mayAutoSelectOnLaunch = false
        storeDeviceBinding(serial, for: scope)
        applyActiveDevice(serial)
        deviceMessage = serial.isEmpty ? L("No device selected") : L("Switched to %@", serial)
        deviceBindingChange = DeviceBindingChange(checkoutPath: scope, serial: serial)
    }

    /// Re-derives status messages that were built in the previous UI language.
    /// Messages that only describe a one-off past event are left as they are.
    func languageDidChange() {
        compiledLogcatRules = logcatRules.compile()
        deviceMessage = hasDeviceSnapshot ? deviceStatusMessage() : L("Detecting ADB devices…")
        if let configStatus { configMessage = configStatus.message }
        packageMessage = packageStatus.message
    }

    private func setPackageStatus(_ status: PackageStatus) {
        packageStatus = status
        packageMessage = status.message
    }

    func chooseProject() {
        chooseProject(relocatingReview: false)
    }

    func chooseReviewProjectLocation() {
        chooseProject(relocatingReview: true)
    }

    private func chooseProject(relocatingReview: Bool) {
        var selected: URL?
        while selected == nil {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = L("Choose Android Project")
            if relocatingReview { panel.message = L("Choose the new location of this same project. Its design review identity will be retained.") }
            if !projectPath.isEmpty { panel.directoryURL = URL(fileURLWithPath: projectPath, isDirectory: true) }
            guard panel.runModal() == .OK, let url = panel.url else { return }

            if let repositoryRoot = GitWorktrees.repositoryRoot(for: url.path) {
                // Selecting a module inside a repository leaves Changes, the
                // branch and worktrees pointing at a different root than the
                // toolbar. Ask for the repository root instead.
                if GitWorktrees.canonical(repositoryRoot) == GitWorktrees.canonical(url.path) {
                    selected = url
                    break
                }
                let alert = NSAlert()
                alert.messageText = L("This Folder Is Inside a Git Repository")
                alert.informativeText = L("%@ is inside the Git repository %@. Terminals, Changes and worktrees use the repository root.",
                                          URL(fileURLWithPath: url.path).lastPathComponent,
                                          URL(fileURLWithPath: repositoryRoot).lastPathComponent)
                alert.addButton(withTitle: L("Use Repository Root"))
                alert.addButton(withTitle: L("Initialize Git Repository Here"))
                alert.addButton(withTitle: L("Choose Another Folder"))
                alert.addButton(withTitle: L("Cancel"))
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    selected = URL(fileURLWithPath: repositoryRoot, isDirectory: true)
                case .alertSecondButtonReturn:
                    do {
                        _ = try GitWorktrees.initialize(at: url.path)
                        log.info("project", "Initialized nested Git repository: \(url.path)")
                        selected = url
                    } catch {
                        showGitInitializationFailure(error)
                    }
                case .alertThirdButtonReturn:
                    continue
                default:
                    return
                }
                continue
            }

            let alert = NSAlert()
            alert.messageText = L("This Folder Is Not a Git Repository")
            alert.informativeText = L("Adby binds terminals and worktrees to Git. Initialize this folder as a repository, or choose a folder inside an existing repository.")
            alert.addButton(withTitle: L("Initialize Git Repository"))
            alert.addButton(withTitle: L("Choose Another Folder"))
            alert.addButton(withTitle: L("Cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                do {
                    _ = try GitWorktrees.initialize(at: url.path)
                    log.info("project", "Initialized Git repository: \(url.path)")
                    selected = url
                } catch {
                    showGitInitializationFailure(error)
                }
            case .alertSecondButtonReturn:
                continue
            default:
                return
            }
        }
        guard let url = selected else { return }
        Task { @MainActor in
            if relocatingReview {
                let confirmation = NSAlert()
                confirmation.messageText = L("Associate This Folder with the Current Review Project?")
                confirmation.informativeText = url.path
                confirmation.addButton(withTitle: L("Continue"))
                confirmation.addButton(withTitle: L("Cancel"))
                guard confirmation.runModal() == .alertFirstButtonReturn else { return }
            }
            guard await switchProject(to: url.path, relocatingReview: relocatingReview) else {
                let alert = NSAlert()
                alert.messageText = L("Project was not changed")
                alert.informativeText = inspector.status
                alert.runModal()
                return
            }
        }
    }

    private func showGitInitializationFailure(_ error: Error) {
        let failure = NSAlert()
        failure.messageText = L("Could Not Initialize Git")
        failure.informativeText = error.localizedDescription
        failure.addButton(withTitle: L("OK"))
        failure.runModal()
    }

    /// Restored projects may still point at a module inside a repository. Give
    /// the user a one-click way to bind Git features to the actual root.
    func useRepositoryRootForCurrentProject() async -> Bool {
        guard projectIsRepositorySubfolder else { return false }
        return await switchProject(to: projectRepositoryRoot)
    }

    /// Explicit repair action for a restored non-Git project. The project stays
    /// open, but terminal/worktree features remain disabled until this succeeds.
    func initializeCurrentProjectGit() throws {
        guard !projectPath.isEmpty else {
            throw GitWorktrees.Failure(message: L("Choose a project first."))
        }
        let root = try GitWorktrees.initialize(at: projectPath)
        projectNeedsGit = false
        projectRepositoryRoot = root
        log.info("project", "Initialized Git repository: \(projectPath)")
    }

    @discardableResult
    func switchProject(to path: String, relocatingReview: Bool = false) async -> Bool {
        guard !switchingProject, !openingInspector else { return false }
        switchingProject = true
        defer { switchingProject = false }
        if let startup = reviewStartup { _ = await startup.value; reviewStartup = nil }
        let saved = relocatingReview ? await inspector.relocateReviewProject(to: path) : await inspector.openReviewProject(path)
        guard saved else { return false }
        projectPath = ReviewProject.normalizedPath(path)
        // The window rebinds terminals to the new primary checkout right after
        // this returns; show its device binding immediately.
        activeCheckoutPath = ""
        activeCheckoutIsPrimary = true
        applyActiveDevice(deviceSerial(for: projectPath))
        let repositoryRoot = GitWorktrees.repositoryRoot(for: projectPath)
        projectNeedsGit = repositoryRoot == nil
        projectRepositoryRoot = repositoryRoot ?? ""
        log.info("project", "Selected project: \(projectPath)")
        defaults.set(projectPath, forKey: "adby.projectPath")
        loadConfig()
        if monitorsDevices {
            refreshPackages()
            refreshProcesses(force: true)
        }
        return true
    }

    /// A project switch or an inspector start is in flight; drive requests must
    /// report `busy` instead of interleaving with it.
    var driveIsBusy: Bool { switchingProject || openingInspector }

    /// All explicit inspections start a blank review, even if inspect mode is already showing.
    @discardableResult
    func openPageInspector() async -> Bool {
        guard !openingInspector, !switchingProject else { return false }
        openingInspector = true
        defer { openingInspector = false }
        if let startup = reviewStartup { _ = await startup.value; reviewStartup = nil }
        let started = await inspector.startInspectorReview(projectPath: projectPath)
        showInspectMode() // Still surface a retained draft or save error if starting over was blocked.
        if started { await captureInspectorPage() }
        return started
    }

    func captureInspectorPage() async {
        await inspector.capture(serial: selectedDeviceReady ? selectedSerial : "",
                                projectPath: projectPath,
                                sourceRoots: config.resolvedSourceRoots(projectRoot: projectPath),
                                package: selectedPackageName,
                                environment: terminalEnvironment())
    }

    func updateActiveCheckout(_ context: CheckoutContext?) {
        let path = context?.path ?? ""
        let isPrimary = context?.isPrimary ?? true
        if path != activeCheckoutPath || isPrimary != activeCheckoutIsPrimary {
            activeCheckoutPath = path
            activeCheckoutIsPrimary = isPrimary
        }
        applyActiveDevice(deviceSerial(for: path.isEmpty ? projectPath : path))
    }

    /// Switches the active device without changing the active checkout. The
    /// automatic verification capture runs on the device bound to the staged
    /// run's checkout, whatever the toolbar currently shows.
    func activateDevice(_ serial: String) {
        applyActiveDevice(serial)
    }

    /// Source search roots for the checkout the user is looking at. A linked
    /// worktree searches its own folder so results match that branch.
    func searchRoots(for context: CheckoutContext?) -> [String] {
        CheckoutSearchRoots.roots(checkout: context?.path,
                                  isPrimary: context?.isPrimary ?? true,
                                  projectRoot: projectPath,
                                  config: config)
    }

    /// Shown in the search window so the scope is never ambiguous.
    func searchScopeLabel(for context: CheckoutContext?) -> String {
        guard let context, !context.isPrimary, !context.path.isEmpty else {
            return projectPath.isEmpty ? "" : URL(fileURLWithPath: projectPath).lastPathComponent
        }
        return context.displayName
    }

    func refreshSearchRoots() {
        let context = activeCheckoutProvider?()
        SourceBrowser.shared.configure(roots: searchRoots(for: context),
                                       scopeLabel: searchScopeLabel(for: context),
                                       editor: config.sourceEditor)
    }

    func loadConfig() {
        defer {
            inspector.configureSources(project: projectPath, extraRoots: config.resolvedSourceRoots(projectRoot: projectPath))
            refreshSearchRoots()
        }
        guard !projectPath.isEmpty else { return }
        do {
            config = try ProjectConfig.load(projectRoot: URL(fileURLWithPath: projectPath))
            let present = FileManager.default.fileExists(atPath: projectPath + "/.adby.json")
            configStatus = .loaded(filePresent: present)
            configMessage = configStatus?.message ?? ""
            let remembered = defaults.string(forKey: "adby.package.\(projectPath)").flatMap { $0.isEmpty ? nil : $0 }
            let detected = config.packageName.isEmpty ? ApplicationIdDetector.detect(projectRoot: projectPath) : nil
            projectPackageName = config.packageName.isEmpty ? (detected ?? "") : config.packageName
            selectedPackageName = remembered ?? projectPackageName
            log.info("project", "\(present ? "Loaded .adby.json" : "No config file, using default scripts") · package \(config.packageName.isEmpty ? "not configured" : config.packageName)\(detected.map { " · applicationId \($0)" } ?? "") · selected package \(selectedPackageName.isEmpty ? "none" : selectedPackageName) · actions " + config.actions.map { "\($0.id)(requiresDevice=\($0.requiresDevice))" }.joined(separator: ", "))
        } catch {
            config = .fallback
            projectPackageName = ApplicationIdDetector.detect(projectRoot: projectPath) ?? ""
            selectedPackageName = projectPackageName
            configStatus = .failed(error.localizedDescription)
            configMessage = configStatus?.message ?? ""
            log.error("project", "Failed to parse config file (\(projectPath)/.adby.json): \(error)")
        }
    }

    func choosePackage(_ name: String) {
        if name != selectedPackageName { log.info("package", "Selected app: \(selectedPackageName.isEmpty ? "none" : selectedPackageName) → \(name.isEmpty ? "none" : name)") }
        selectedPackageName = name
        if !projectPath.isEmpty {
            defaults.set(name, forKey: "adby.package.\(projectPath)")
        }
        appProcesses = []
        observedAppProcesses = nil
        refreshProcesses(force: true)
    }

    /// Inventory commands run on a worker queue: `dumpsys package` can be large.
    /// One dump is used to classify debuggability, avoiding one ADB roundtrip per package.
    func refreshPackages() {
        guard !isShuttingDown, !isRefreshingPackages else { return }
        guard selectedDeviceReady else {
            installedApps = []
            setPackageStatus(.noDevice)
            return
        }
        let serial = selectedSerial
        let epoch = inventoryEpoch
        let env = processEnvironment()
        isRefreshingPackages = true
        setPackageStatus(.scanning)
        let started = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (listExit, list) = Self.capture("adb", arguments: ["-s", serial, "shell", "pm", "list", "packages", "-3", "-U"], environment: env)
            let (allListExit, allList) = Self.capture("adb", arguments: ["-s", serial, "shell", "pm", "list", "packages", "-U"], environment: env)
            let (dumpExit, dump) = Self.capture("adb", arguments: ["-s", serial, "shell", "dumpsys", "package"], environment: env)
            let apps = PackageDiscovery.parse(list, packageDump: dumpExit == 0 ? dump : "")
            let allPackages = PackageDiscovery.parse(allList, packageDump: "")
            Task { @MainActor [weak self] in
                guard let self, !self.isShuttingDown else { return }
                guard self.selectedSerial == serial, self.selectedDeviceReady, self.inventoryEpoch == epoch else {
                    self.log.debug("package", "Discarded stale app scan result (\(serial), epoch \(epoch))")
                    return
                }
                self.isRefreshingPackages = false
                self.installedApps = apps
                self.allInstalledPackages = allListExit == 0 ? allPackages : apps
                self.logcatMetadata.updatePackages(self.allInstalledPackages.compactMap { app in
                    app.uid.map { LogcatPackageMetadata(packageName: app.name, uid: $0) }
                })
                self.logcatCompletionPackages = self.allInstalledPackages.map(\.name).sorted()
                if listExit != 0 {
                    self.setPackageStatus(.failed(String(list.prefix(180))))
                    self.log.error("package", "App scan failed (\(serial)): \(DiagnosticLog.excerpt(list))")
                } else {
                    let debugCount = apps.filter { $0.debuggable == true }.count
                    let unknown = apps.filter { $0.debuggable == nil }.count
                    self.setPackageStatus(.scanned(total: apps.count, debuggable: debugCount))
                    self.log.info("package", "Scan finished (\(serial)) · \(DiagnosticLog.duration(since: started)) · third-party \(apps.count) · debuggable \(debugCount) · unknown \(unknown)" + (dumpExit == 0 ? "" : " · dumpsys package failed exit \(dumpExit)"))
                }
                if self.selectedPackageName.isEmpty {
                    self.selectedPackageName = apps.first(where: { $0.debuggable == true })?.name ?? ""
                    if !self.selectedPackageName.isEmpty { self.log.info("package", "Auto-selected app: \(self.selectedPackageName)") }
                } else if self.selectedPackageName == self.projectPackageName,
                          !apps.contains(where: { $0.name == self.projectPackageName }) {
                    // Debug builds often install as `<applicationId>.debug` (applicationIdSuffix).
                    let variants = apps.filter { $0.name.hasPrefix(self.projectPackageName + ".") }
                    if let variant = variants.first(where: { $0.debuggable == true }) ?? variants.first {
                        self.log.info("package", "Project package \(self.projectPackageName) not installed; selecting \(variant.name) instead")
                        self.selectedPackageName = variant.name
                    }
                }
                self.refreshProcesses(force: true)
            }
        }
    }

    func refreshProcesses(force: Bool = false) {
        guard !isShuttingDown else { return }
        guard selectedDeviceReady else {
            appProcesses = []
            observedAppProcesses = nil
            return
        }
        guard !processRefreshInFlight else { return }
        if !force && Date().timeIntervalSince(lastProcessRefresh) < 3 { return }
        lastProcessRefresh = Date()
        processRefreshInFlight = true
        let serial = selectedSerial
        let epoch = inventoryEpoch
        let env = processEnvironment()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let (status, raw) = Self.capture("adb", arguments: ["-s", serial, "shell", "ps", "-A", "-o", "PID,NAME,UID"], environment: env, quiet: true)
            let output: String
            if status == 0 { output = raw }
            else {
                output = Self.capture("adb", arguments: ["-s", serial, "shell", "ps", "-A", "-o", "PID,NAME"], environment: env, quiet: true).1
            }
            let processes = ProcessDiscovery.parse(output)
            Task { @MainActor [weak self] in
                guard let self, !self.isShuttingDown else { return }
                self.processRefreshInFlight = false
                guard self.selectedSerial == serial, self.selectedDeviceReady, self.inventoryEpoch == epoch else { return }
                self.deviceProcesses = processes
                self.logcatMetadata.updateProcesses(processes.map {
                    LogcatProcessMetadata(pid: $0.pid, processName: $0.name, uid: $0.uid)
                })
                self.logcatCompletionProcesses = Array(Set(processes.map(\.name))).sorted()
                let package = self.selectedPackageName
                let known = self.allInstalledPackages.first(where: { $0.name == package })
                    ?? self.installedApps.first(where: { $0.name == package })
                let selected = processes.filter { process in
                    guard !package.isEmpty else { return false }
                    if process.name == package || process.name.hasPrefix(package + ":") { return true }
                    guard let processUID = process.uid, let packageUID = known?.uid, processUID == packageUID else { return false }
                    let packagesForUID = self.allInstalledPackages.filter { $0.uid == packageUID }
                    return packagesForUID.count <= 1
                }
                let sorted = selected.sorted { $0.name == package && $1.name != package || ($0.name == $1.name && $0.pid < $1.pid) }
                if sorted != self.appProcesses {
                    let describe: ([AppProcess]) -> String = { $0.isEmpty ? "not running" : $0.map { "\($0.name)=\($0.pid)" }.joined(separator: ", ") }
                    self.log.info("process", "\(package) processes changed: \(describe(self.appProcesses)) → \(describe(sorted))")
                }
                self.appendLifecycleEvents(previous: self.observedAppProcesses, current: sorted, package: package)
                self.observedAppProcesses = sorted
                self.appProcesses = sorted
            }
        }
    }

    private func appendLifecycleEvents(previous: [AppProcess]?, current: [AppProcess], package: String) {
        guard isLogcatRunning, let previous, !package.isEmpty else { return }
        let currentPIDs = Set(current.map(\.pid))
        let previousPIDs = Set(previous.map(\.pid))
        let ended = previous.filter { !currentPIDs.contains($0.pid) || !current.contains($0) }
        let started = current.filter { !previousPIDs.contains($0.pid) || !previous.contains($0) }
        let now = Date()
        let events = ended.map {
            LogcatEntry.systemEvent(.processEnded, processName: $0.name, pid: $0.pid, uid: $0.uid,
                                    associatedPackage: package, capturedAt: now, deviceTimestamp: now)
        } + started.map {
            LogcatEntry.systemEvent(.processStarted, processName: $0.name, pid: $0.pid, uid: $0.uid,
                                    associatedPackage: package, capturedAt: now, deviceTimestamp: now)
        }
        guard !events.isEmpty else { return }
        receivedLogLines += events.count
        logEntries = Array((logEntries + events).suffix(logcatBufferLimit))
    }

    private func makeProcess(command: String, arguments: [String], projectWorkingDirectory: Bool = false) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = [command] + arguments
        p.environment = processEnvironment()
        p.standardInput = FileHandle.nullDevice
        if projectWorkingDirectory && !projectPath.isEmpty {
            p.currentDirectoryURL = URL(fileURLWithPath: projectPath, isDirectory: true)
        }
        return p
    }

    private func consume(_ pipe: Pipe, onEOF: (@MainActor () -> Void)? = nil, handler: @escaping @MainActor (String) -> Void) {
        pipe.fileHandleForReading.readabilityHandler = { file in
            let data = file.availableData
            if data.isEmpty {
                file.readabilityHandler = nil
                if let onEOF { Task { @MainActor in onEOF() } }
                return
            }
            let chunk = String(decoding: data, as: UTF8.self)
            Task { @MainActor in handler(chunk) }
        }
    }

    func startLogcat() {
        guard !isShuttingDown else { return }
        guard selectedDeviceReady else { appendConsole(L("The target device is offline; wait for it to reconnect or switch devices manually.") + "\n"); return }
        stopLogcat()
        let serial = selectedSerial
        let process = makeProcess(command: "adb", arguments: ["-s", serial, "logcat", "-v", "threadtime", "-v", "uid", "-v", "year", "-b", "main,system,crash"])
        let output = Pipe()
        let errors = Pipe()
        let buffer = LogcatStreamBuffer(maxBufferedLines: 5_000)
        logStreamBuffer = buffer
        process.standardOutput = output
        process.standardError = errors
        // Read ADB stdout on its callback queue. Never schedule one MainActor
        // task per log chunk: busy devices could starve TextFields and scrolling.
        output.fileHandleForReading.readabilityHandler = { [weak buffer] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil; return }
            buffer?.append(data)
        }
        consume(errors) { [weak self] in
            self?.appendConsole("[logcat] " + $0)
            self?.log.warning("logcat", "stderr: " + $0)
        }
        process.terminationHandler = { [weak self] p in
            Task { @MainActor [weak self] in
                guard let self, self.logProcess === p else { return }
                self.flushLogcat()
                self.stopLogcat(reason: "process exited (\(Self.describeExit(p)))")
                self.appendConsole(L("[logcat] Exited · exit %@", p.terminationStatus) + "\n")
            }
        }
        do {
            try ProcessSupervisor.shared.start(process)
            logProcess = process
            isLogcatRunning = true
            observedAppProcesses = nil
            droppedLogLines = 0
            logcatSessionStart = Date()
            logcatSessionReceived = 0
            logcatSessionDropped = 0
            unloggedDroppedLines = 0
            log.info("logcat", "Started · \(DiagnosticLog.commandLine("adb", process.arguments?.dropFirst().map { $0 } ?? [])) · pid \(process.processIdentifier) · app \(selectedPackageName.isEmpty ? "none" : selectedPackageName)")
            logFlushTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.flushLogcat() }
            }
            refreshProcesses(force: true)
            appendConsole(L("[logcat] Started: %@", serial) + "\n")
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            logStreamBuffer = nil
            appendConsole(L("[logcat] Failed to start: %@", error.localizedDescription) + "\n")
            log.error("logcat", "Failed to start (\(serial)): \(error.localizedDescription)")
        }
    }

    func restartLogcat() {
        guard selectedDeviceReady else { return }
        stopLogcat(reason: "restart requested")
        startLogcat()
    }

    func stopLogcat(reason: String = "stopped manually") {
        logFlushTimer?.invalidate()
        logFlushTimer = nil
        flushLogcat()
        if let p = logProcess {
            log.info("logcat", "Stopped: \(reason) · duration \(DiagnosticLog.duration(since: logcatSessionStart)) · received \(logcatSessionReceived) lines · dropped \(logcatSessionDropped) lines")
            (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            (p.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            ProcessSupervisor.shared.stop(p)
        }
        logProcess = nil
        logStreamBuffer = nil
        isLogcatRunning = false
    }

    func clearLogs() {
        log.debug("logcat", "Cleared viewer (\(logEntries.count) lines)")
        logEntries = []
        logcatCompletionVocabulary = .empty
        logStreamBuffer?.reset()
        droppedLogLines = 0
    }

    func filterLogEntries(_ entries: [LogcatEntry], query: LogcatQuery, minimumLevel: String,
                          onlyApp: Bool, processName: String) -> [LogcatEntry] {
        let pipeline = LogcatFilterPipeline(
            selectedPackage: selectedPackageName,
            appOnly: onlyApp,
            selectedProcessName: onlyApp && !processName.isEmpty ? processName : nil,
            minimumLevel: minimumLevel,
            rules: compiledLogcatRules,
            query: query,
            now: Date())
        return pipeline.filter(entries)
    }

    @discardableResult
    func addLogcatRule(name: String, query: String, enabled: Bool) -> UUID {
        let rule = LogcatRule(name: name, query: query, isEnabled: enabled)
        logcatRules.rules.append(rule)
        log.info("rules", "Added Base Rule \"\(name)\": \(query) (\(enabled ? "enabled" : "disabled"))")
        return rule.id
    }

    func deleteLogcatRule(_ id: UUID) {
        if let rule = logcatRules.rules.first(where: { $0.id == id }) {
            log.info("rules", "Deleted Base Rule \"\(rule.name)\": \(rule.query)")
        }
        logcatRules.rules.removeAll { $0.id == id }
    }

    /// Runs at most four times per second instead of once per ADB pipe read.
    private func flushLogcat() {
        guard let buffer = logStreamBuffer else { return }
        let batch = buffer.drainLatest(maxLines: 750)
        if batch.dropped > 0 {
            droppedLogLines += batch.dropped
            logcatSessionDropped += batch.dropped
            unloggedDroppedLines += batch.dropped
        }
        // Drops can happen four times a second; aggregate them into at most one line per 10 s.
        if unloggedDroppedLines > 0 && Date().timeIntervalSince(lastDropLog) >= 10 {
            log.warning("logcat", "High volume: dropped \(unloggedDroppedLines) lines (\(logcatSessionDropped) this session)")
            unloggedDroppedLines = 0
            lastDropLog = Date()
        }
        logcatSessionReceived += batch.lines.count
        guard !batch.lines.isEmpty else { return }
        let capturedAt = Date()
        let deviceYear = Calendar.current.component(.year, from: capturedAt)
        let enriched = batch.lines.map {
            logcatMetadata.ingest($0, capturedAt: capturedAt, deviceYear: deviceYear)
        }
        // One Published state update per batch; never per log line.
        receivedLogLines += enriched.count
        logEntries = Array((logEntries + enriched).suffix(logcatBufferLimit))
        logcatCompletionVocabulary = LogcatCompletionVocabulary.build(from: logEntries.suffix(2_000))
    }

    func startMirror() {
        guard !isShuttingDown else { return }
        guard selectedDeviceReady else { appendConsole(L("The target device is offline; wait for it to reconnect or switch devices manually.") + "\n"); return }
        mirrorVisible = true
        if mirror.isActive { return }
        log.info("mirror", "Starting embedded mirror for \(selectedSerial)")
        mirror.start(serial: selectedSerial, environment: processEnvironment())
    }

    func stopMirror() {
        mirror.stop()
    }

    func toggleMirrorPane() {
        if mirrorVisible { Task { await hideMirrorPane() } } else { showMirrorPane() }
    }

    func showMirrorPane() {
        mirrorVisible = true
        if selectedDeviceReady { startMirror() }
    }

    /// Idempotent setter for the drive layer; `toggleMirrorPane` is UI-only.
    func setMirrorVisible(_ visible: Bool) {
        guard visible != mirrorVisible else { return }
        if visible { showMirrorPane() } else { Task { await hideMirrorPane() } }
    }

    /// Saves any open annotation before the inspector disappears with the column.
    func hideMirrorPane() async {
        guard await exitInspectMode() else { return }
        mirrorVisible = false
        pendingResumeMirror = false
        stopMirror()
    }

    /// Shows the inspector in the mirror column without starting a new review.
    func showInspectMode() {
        if !mirrorVisible { showMirrorPane() }
        isInspecting = true
    }

    @discardableResult
    func exitInspectMode() async -> Bool {
        guard isInspecting else { return true }
        guard await inspector.finishReviewEditing() else { return false }
        isInspecting = false
        return true
    }

    private func mirrorStateChanged() {
        let state = mirror.state
        isMirrorLaunching = state == .launching
        if case .running = state { isMirrorRunning = true } else { isMirrorRunning = false }
    }
    func runAction(_ action: ActionConfig, in context: CheckoutContext? = nil) {
        guard !isShuttingDown else { return }
        guard runningActionID == nil else {
            appendConsole(L("A script is already running; stop it first.") + "\n")
            log.warning("script", "Refused to run \(action.id): \(runningActionID ?? "") is running")
            return
        }
        guard !projectPath.isEmpty else {
            appendConsole(L("Choose an Android project first.") + "\n")
            log.warning("script", "Refused to run \(action.id): no project selected")
            return
        }
        let serial = deviceSerial(for: context?.path)
        guard !action.requiresDevice || isDeviceReady(serial) else {
            appendConsole((serial.isEmpty
                ? L("This script needs an online device; no device is selected.")
                : L("This script needs an online device; target %@ is unavailable.", serial)) + "\n")
            log.warning("script", "Refused to run \(action.id): needs an online device, target \(serial.isEmpty ? "none" : serial) unavailable")
            return
        }
        if action.confirm {
            let alert = NSAlert()
            alert.messageText = L("Run “%@”?", action.title)
            alert.informativeText = action.command
            alert.addButton(withTitle: L("Run"))
            alert.addButton(withTitle: L("Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else {
                log.info("script", "User canceled \(action.id)")
                return
            }
        }
        // Snapshot the target now; switching worktree or device while this runs
        // must not move the build or the install.
        let location = buildLocation(for: context)
        let environment = processEnvironment(projectDirectory: location.directory,
                                             worktreeRoot: location.root,
                                             branch: location.branch,
                                             serial: serial)
        let deviceName = deviceDisplayName(serial)
        let branch = (location.branch?.isEmpty == false)
            ? location.branch! : URL(fileURLWithPath: location.root).lastPathComponent
        let run = TaskRun(id: UUID(), actionID: action.id, actionTitle: action.title, branch: branch,
                          root: location.root, directory: location.directory,
                          deviceSerial: serial, deviceName: deviceName, startedAt: Date())
        if location.missingModule {
            appendConsole(L("[Script] This repository has no %@ in the selected worktree; running from the worktree root.",
                            URL(fileURLWithPath: projectPath).lastPathComponent) + "\n")
        }
        // A project's action configuration is trusted local code; never execute it automatically.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", action.command]
        p.currentDirectoryURL = URL(fileURLWithPath: location.directory, isDirectory: true)
        p.environment = environment
        // An inherited terminal stdin gets `zsh -l` and Gradle stopped by SIGTTIN/SIGTTOU
        // once they touch the tty from their own process group, hanging the action forever.
        p.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        p.standardOutput = output
        p.standardError = errors
        let header = """
            # \(action.title) (\(action.id))
            # Started: \(Date())
            # Command: \(action.command)
            # Worktree: \(location.root)
            # Directory: \(location.directory)
            # Branch: \(branch)
            # Device: \(serial.isEmpty ? "none" : serial) (\(deviceName)) (\(isDeviceReady(serial) ? "online" : "unavailable")) · requiresDevice=\(action.requiresDevice)
            # App: \(selectedPackageName.isEmpty ? "none" : selectedPackageName)
            """
        let transcript = log.makeTranscript(name: action.id, header: header)
        // Output can still arrive after the shell exits; close only once both pipes hit EOF.
        let closer = TranscriptCloser(transcript: transcript, openPipes: 2)
        consume(output, onEOF: closer.pipeClosed) { [weak self] in self?.appendConsole($0); transcript.append($0) }
        consume(errors, onEOF: closer.pipeClosed) { [weak self] in self?.appendConsole($0); transcript.append($0) }
        p.terminationHandler = { [weak self] process in
            Task { @MainActor [weak self] in
                guard let self, self.scriptProcess === process else { return }
                let exit = Self.describeExit(process)
                let elapsed = DiagnosticLog.duration(since: self.scriptStartedAt)
                closer.finish(footer: "# Finished: \(exit) · elapsed \(elapsed)")
                let level: DiagnosticLog.Level = process.terminationStatus == 0 ? .info : .warning
                self.log.log(level, "script", "\(action.id) finished: \(exit) · elapsed \(elapsed) · worktree \(run.root) · device \(run.deviceSerial.isEmpty ? "none" : run.deviceSerial) · output \(transcript.url.path)")
                self.scriptTranscript = nil
                self.runningActionID = nil
                self.scriptProcess = nil
                self.activeActionRequiresDevice = false
                self.actionDeviceSerial = ""
                self.activeTask = nil
                self.lastTaskResult = TaskResult(
                    id: run.id, actionID: run.actionID, actionTitle: run.actionTitle, branch: run.branch,
                    root: run.root, directory: run.directory,
                    deviceSerial: run.deviceSerial, deviceName: run.deviceName,
                    succeeded: process.terminationStatus == 0,
                    exitDescription: exit, elapsed: elapsed)
                self.appendConsole("\n" + L("[%@] Finished · exit %@", action.title, process.terminationStatus) + "\n")
                self.refreshProcesses(force: true)
            }
        }
        appendConsole("\n$ \(action.title): \(action.command)\n")
        do {
            try ProcessSupervisor.shared.start(p)
            scriptProcess = p
            runningActionID = action.id
            activeActionRequiresDevice = action.requiresDevice
            actionDeviceSerial = serial
            activeTask = run
            lastTaskResult = nil
            scriptTranscript = transcript
            scriptStartedAt = Date()
            log.info("script", "Started \(action.id) \"\(action.title)\" · pid \(p.processIdentifier) · worktree \(run.root) · directory \(run.directory) · device \(serial.isEmpty ? "none" : serial) · command: \(action.command) · output \(transcript.url.path)")
        } catch {
            appendConsole(L("[Script] Failed to start: %@", error.localizedDescription) + "\n")
            transcript.close(footer: "# Failed to start: \(error.localizedDescription)")
            log.error("script", "\(action.id) failed to start: \(error.localizedDescription)")
            activeTask = nil
            lastTaskResult = TaskResult(id: run.id, actionID: run.actionID, actionTitle: run.actionTitle,
                                        branch: run.branch, root: run.root, directory: run.directory,
                                        deviceSerial: run.deviceSerial, deviceName: run.deviceName,
                                        succeeded: false, exitDescription: error.localizedDescription,
                                        elapsed: "—")
        }
    }

    func clearTaskResult() {
        guard activeTask == nil else { return }
        lastTaskResult = nil
    }

    func cancelAction() {
        guard let process = scriptProcess, process.isRunning else { return }
        ProcessSupervisor.shared.stop(process)
        appendConsole(L("[Script] Stop signal sent.") + "\n")
        log.info("script", "Sent stop signal to \(runningActionID ?? "script") · pid \(process.processIdentifier)")
        scriptTranscript?.append("\n[Adby] Stop signal sent\n")
    }

    func openProjectFolder() {
        guard !projectPath.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: projectPath, isDirectory: true))
    }

    /// Shuts down child processes on quit so their final state is logged.
    func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        deviceFallbackTimer?.invalidate()
        deviceFallbackTimer = nil
        deviceReconnectTask?.cancel()
        deviceReconnectTask = nil
        deviceRefreshPending = false
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
        if let monitor = deviceMonitor {
            deviceMonitor = nil
            monitor.terminationHandler = nil
            (monitor.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            (monitor.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            log.info("device", "Stopping adb device monitor · pid \(monitor.processIdentifier)")
            ProcessSupervisor.shared.stop(monitor)
        }
        log.info("app", "Quit: Logcat \(isLogcatRunning ? "running" : "not running") · mirror \(isMirrorRunning ? "running" : "not running") · script \(runningActionID ?? "none")")
        stopLogcat(reason: "app quit")
        mirror.stop(synchronous: true)
        if let p = scriptProcess {
            ProcessSupervisor.shared.stop(p)
            scriptTranscript?.close(footer: "# Script stopped when Adby quit")
        }
        scriptProcess = nil
        scriptTranscript = nil
        runningActionID = nil
        inspector.cancelInspectorWork()
        SourceBrowser.shared.cancel()
    }

    @MainActor
    private final class TranscriptCloser {
        private let transcript: DiagnosticLog.Transcript
        private var openPipes: Int
        private var footer: String?

        init(transcript: DiagnosticLog.Transcript, openPipes: Int) {
            self.transcript = transcript
            self.openPipes = openPipes
        }

        func pipeClosed() { openPipes -= 1; closeIfDone() }
        func finish(footer: String) { self.footer = footer; closeIfDone() }

        private func closeIfDone() {
            guard openPipes <= 0, let footer else { return }
            transcript.close(footer: footer)
        }
    }

    nonisolated static func describeExit(_ process: Process) -> String {
        process.terminationReason == .uncaughtSignal
            ? "signal \(process.terminationStatus)" : "exit \(process.terminationStatus)"
    }

    private func appendConsole(_ text: String) {
        console += text
        if console.count > 100_000 { console = String(console.suffix(100_000)) }
    }
}

private enum ConfigStatus {
    case loaded(filePresent: Bool)
    case failed(String)

    var message: String {
        switch self {
        case .loaded(true): return L("Loaded .adby.json")
        case .loaded(false): return L("Using default scripts; you can add .adby.json to the project root")
        case .failed(let error): return L("Failed to parse config file: %@", error)
        }
    }
}

private enum PackageStatus {
    case needsDevice, noDevice, deviceOffline, scanning
    case failed(String)
    case scanned(total: Int, debuggable: Int)

    var message: String {
        switch self {
        case .needsDevice: return L("Select a device to scan for debuggable apps")
        case .noDevice: return L("No device connected")
        case .deviceOffline: return L("Target device offline; will rescan after it reconnects")
        case .scanning: return L("Scanning device apps…")
        case .failed(let output): return L("App scan failed: %@", output)
        case .scanned(let total, let debuggable): return L("%@ third-party apps, %@ confirmed debuggable", total, debuggable)
        }
    }
}
#endif
