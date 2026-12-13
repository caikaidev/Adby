#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore
import AdbyAgentKit

/// A bare SwiftPM executable has no app bundle, so macOS never makes it a regular
/// foreground app: windows show, but keystrokes keep going to the launching terminal.
final class AdbyAppDelegate: NSObject, NSApplicationDelegate {
    var finishReviewEditing: (@MainActor () async -> Bool)?
    var showReview: (@MainActor () -> Void)?
    private var terminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let finishReviewEditing else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating = true
        Task { @MainActor in
            let saved = await finishReviewEditing()
            if !saved {
                showReview?()
                let alert = NSAlert()
                alert.messageText = L("Unable to save the design review")
                alert.informativeText = L("Your input is retained. Resolve the save error or cancel the annotation before quitting.")
                alert.runModal()
            }
            terminating = false
            sender.reply(toApplicationShouldTerminate: saved)
        }
        return .terminateLater
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Theme.applyAppearance(UserDefaults.standard.string(forKey: "adby.appearance") ?? "system")
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        DriveServer.shared.stop()
        ACPProcessRegistry.terminateAll()
        HookProcessRegistry.terminateAll()
        ProcessSupervisor.shared.shutdown()
        DiagnosticLog.shared.info("app", "===== Normal exit =====")
        DiagnosticLog.shared.flush()
    }
}

@main
struct AdbyApp: App {
    private static let instanceLock = SingleInstanceLock()
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(AdbyAppDelegate.self) private var appDelegate
    @StateObject private var model = AdbyModel(reviewRepository: ReviewRepository())
    @StateObject private var terminal = TerminalWorkspace()
    @StateObject private var layout = WorkspacePreferences()
    @StateObject private var panels = WorkspacePanels()
    @StateObject private var language = LanguageSettings()
    @StateObject private var shortcuts = KeyboardShortcuts()
    /// One ACP session shared by the agent window and the design review panel:
    /// sending a review must not require the agent window to own the connection.
    @StateObject private var acp = ACPConnectionModel()
    /// One agent conversation per checkout; the primary entry wraps `acp`,
    /// worktree entries own their models. Bound from the main window's
    /// `onAppear` alongside the review loop.
    @StateObject private var checks = VerificationStore()
    @StateObject private var agentSessions = AgentSessionStore()
    /// App-level owner of the review → fix → /tap-check → verify loop, so a
    /// staged "Send & Verify" run survives closing the inspector sidebar or
    /// the main window. The models are bound in the main window's `onAppear`.
    @StateObject private var reviewLoop = ReviewAgentLoopCoordinator()

    init() {
        // `Adby open …` is the CLI; it must run before the instance lock and
        // before NSApplication exists.
        if case .cli(let parsed) = DriveEntrypoint.decision(from: CommandLine.arguments) {
            switch parsed {
            case .success(let command):
                exit(DriveEntrypoint.run(command))
            case .failure(let error):
                let message = (error.errorDescription ?? "Invalid arguments") + "\n\n"
                FileHandle.standardError.write(Data(message.utf8))
                let code: DriveExitCode
                switch error {
                case .usage: code = .usage
                case .badRequest: code = .badRequest
                }
                exit(code.rawValue)
            }
        }
        let lockURL = DrivePaths.instanceLockURL()
        do {
            if let owner = try Self.instanceLock.acquire(at: lockURL) {
                if owner > 0 {
                    NSRunningApplication(processIdentifier: owner)?.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                }
                exit(0)
            }
        } catch {
            FileHandle.standardError.write(Data("Adby instance lock: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        // Before the StateObjects are created, so the session header comes first in the log.
        Diagnostics.startSession()
    }

    var body: some Scene {
        WindowGroup("Adby") {
            AdbyView()
                .environmentObject(model)
                .environmentObject(terminal)
                .environmentObject(layout)
                .environmentObject(panels)
                .environmentObject(language)
                .environmentObject(acp)
                .environmentObject(reviewLoop)
                .environmentObject(agentSessions)
                .environmentObject(checks)
                .environment(\.locale, language.language.locale)
                .frame(minWidth: 720, minHeight: 640)
                .onAppear {
                    reviewLoop.bind(model: model, acp: acp)
                    // Every conversation (primary included) reports its settled
                    // prompts through the store; the loop advances only the run
                    // bound to the completing conversation's checkout.
                    agentSessions.workspaceEnvironment = { [weak terminal, weak model] path in
                        guard let model else { return [:] }
                        let context = terminal?.workspaces.first { $0.path == path }
                            ?? CheckoutContext(path: path, kind: path == model.projectPath ? .primary : .linked,
                                               branch: nil, head: nil, managed: false)
                        return model.terminalEnvironment(for: context)
                    }
                    agentSessions.onPromptCompleted = { [weak reviewLoop, weak checks] conversation, checkout in
                        checks?.completed(conversation, checkout: checkout)
                        reviewLoop?.handlePromptCompleted(from: conversation, checkout: checkout)
                    }
                    agentSessions.bind(primary: acp)
                    agentSessions.mainProjectDidChange(model.projectPath)
                    appDelegate.finishReviewEditing = { await model.inspector.prepareForTermination() }
                    appDelegate.showReview = { model.showInspectMode() }
                    shortcuts.install { model.shortcutCommands(
                        openInspector: openPageInspector,
                        openNewWorktree: { NotificationCenter.default.post(name: .adbyOpenNewWorktree, object: nil) },
                        canAddWorktree: { terminal.primaryContext != nil }) }
                }
                .onChange(of: model.projectPath) { _, path in
                    agentSessions.mainProjectDidChange(path)
                }
                .task {
                    await AutomationLauncher.runIfRequested(model: model)
                }
                .task {
                    DriveServer.shared.configure(
                        model: model, terminals: terminal, layout: layout, panels: panels,
                        openWindow: { window in
                            switch window {
                            case .agent: openWindow(id: ACPConnectionView.windowID)
                            case .shortcuts: openWindow(id: KeyboardShortcutsView.windowID)
                            }
                        })
                    DriveServer.shared.start()
                }
        }
        .defaultSize(width: 1250, height: 800)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(L("Keyboard Shortcuts…")) { openWindow(id: KeyboardShortcutsView.windowID) }
                    .keyboardShortcut(",", modifiers: .command)
                LanguagePicker(settings: language)
            }
            CommandMenu(L("Device")) {
                ForEach(model.shortcutCommands(
                    openInspector: openPageInspector,
                    openNewWorktree: { NotificationCenter.default.post(name: .adbyOpenNewWorktree, object: nil) },
                    canAddWorktree: { terminal.primaryContext != nil })) { command in
                    Button(shortcuts.title(command)) { command.perform() }
                        .disabled(!command.enabled)
                }
                Divider()
                Button(L("Open Screenshot Folder")) { model.openScreenshotFolder() }
            }
            CommandMenu(L("Agent")) {
                Button(L("ACP Connection…")) { openWindow(id: ACPConnectionView.windowID) }

            }
            CommandGroup(after: .help) {
                Divider()
                Button(L("Open Log Folder")) { Diagnostics.openLogFolder() }
                Button(L("Export Diagnostic Bundle…")) { Diagnostics.exportBundle() }
            }
        }

        Window(L("Keyboard Shortcuts"), id: KeyboardShortcutsView.windowID) {
            KeyboardShortcutsView(shortcuts: shortcuts, model: model)
                .environmentObject(language)
        }
        .windowResizability(.contentSize)

        Window(L("ACP Agent"), id: ACPConnectionView.windowID) {
            AgentWindowView()
                .environmentObject(model)
                .environmentObject(language)
                .environmentObject(acp)
                .environmentObject(reviewLoop)
                .environmentObject(agentSessions)
                .environmentObject(checks)
                .environmentObject(terminal)
        }
        .defaultSize(width: 800, height: 700)
    }

    private func openPageInspector() {
        Task { await model.openPageInspector() }
    }
}
#else
import Foundation
@main
struct UnsupportedPlatform {
    static func main() {
        print("Adby is a macOS SwiftUI desktop application.")
    }
}
#endif
