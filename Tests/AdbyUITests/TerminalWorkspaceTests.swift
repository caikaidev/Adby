#if os(macOS)
import AppKit
import SwiftTerm
import SwiftUI
import AdbyCore
import XCTest
@testable import Adby

@MainActor
final class TerminalWorkspaceTests: XCTestCase {
    // SwiftPM tests have no foreground application. Model the key-window state
    // without activating the test runner or stealing the user's keyboard.
    private final class KeyboardWindow: NSWindow {
        var simulatedKeyWindow = true
        override var isKeyWindow: Bool { simulatedKeyWindow }
    }
    func testTabsShareWidthAndScrollOnlyBelowMinimum() {
        XCTAssertEqual(SessionTabStrip.tabWidth(available: 380, count: 0), 0)
        for count in 1...8 {
            let width = SessionTabStrip.tabWidth(available: 1097, count: count)
            let total = width * CGFloat(count) + SessionTabStrip.gap * CGFloat(count - 1)
            XCTAssertEqual(total, 1097, accuracy: 0.001)
        }
        XCTAssertEqual(SessionTabStrip.tabWidth(available: 420, count: 8), SessionTabStrip.minimumTabWidth)
        XCTAssertEqual(SessionTabStrip.tabWidth(available: 1, count: 2), SessionTabStrip.minimumTabWidth)
    }

    func testPerCheckoutPaneRestorationAtTerminalLimit() throws {
        _ = NSApplication.shared
        let suite = "adby-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let workspace = TerminalWorkspace(defaults: defaults)
        defer { workspace.stopAll(); defaults.removePersistentDomain(forName: suite) }
        workspace.configure(projectPath: NSTemporaryDirectory())
        workspace.maximumSessions = 2
        let primary = try XCTUnwrap(workspace.primaryContext)
        let linked = CheckoutContext(path: NSHomeDirectory(), kind: .linked,
                                     branch: "feature", head: nil, managed: true)
        let first = workspace.selectedID
        workspace.showPane(.agent, split: false)
        workspace.splitTerminal(stacked: true)
        let second = workspace.selectedID
        XCTAssertNotEqual(first, second)
        let saved = workspace.arrangement
        XCTAssertEqual(saved.tree.leaves, [.shell(first), .agent, .shell(second)])
        workspace.activateWorkspace(linked)
        XCTAssertEqual(workspace.activeContext?.path, linked.path)
        XCTAssertEqual(workspace.arrangement.focus, .empty)
        workspace.showPane(.history)
        workspace.activateWorkspace(primary)
        XCTAssertEqual(workspace.arrangement, saved)
        workspace.activateWorkspace(linked)
        XCTAssertEqual(workspace.arrangement.focus, .history)
        workspace.close(second)
        XCTAssertEqual(workspace.activeContext?.path, linked.path)
        workspace.activateWorkspace(primary)
        XCTAssertEqual(workspace.arrangement.tree.leaves, [.shell(first), .agent])
        XCTAssertEqual(workspace.selectedID, first)
    }

    func testLimitSelectionCloseAndReopen() throws {
        _ = NSApplication.shared
        let workspace = TerminalWorkspace()
        workspace.maximumSessions = 3
        let first = workspace.sessions[0]
        let second = try XCTUnwrap(workspace.add())
        XCTAssertTrue(workspace.active === second)
        XCTAssertNotNil(workspace.add())
        let selected = workspace.selectedID
        for _ in 0..<10 { XCTAssertNil(workspace.add()) }
        XCTAssertEqual(workspace.sessions.count, 3)
        XCTAssertEqual(workspace.selectedID, selected)
        workspace.select(first.id)
        XCTAssertTrue(workspace.active === first.controller)
        workspace.close(selected)
        XCTAssertEqual(workspace.selectedID, first.id)
        XCTAssertNotNil(workspace.add())
        workspace.close(workspace.selectedID)
        workspace.close(workspace.selectedID)
        workspace.close(workspace.selectedID)
        XCTAssertEqual(workspace.sessions.count, 1)
        XCTAssertTrue(workspace.active === first.controller)
    }

    func testTabShortcutsAndDeferredFocusAfterMount() throws {
        _ = NSApplication.shared
        let workspace = TerminalWorkspace()
        let first = workspace.active
        let second = try XCTUnwrap(workspace.add())
        let window = KeyboardWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { workspace.stopAll(); window.close() }
        let host = NSView(frame: window.contentView!.bounds)
        window.contentView = host
        for controller in [first, second] {
            controller.start(directory: "/tmp",
                             environment: ["SHELL": "/bin/sh", "PATH": "/usr/bin:/bin"], serial: "")
        }
        workspace.select(workspace.sessions[0].id)
        host.addSubview(first.container)
        let firstView = try XCTUnwrap(first.container.subviews.first as? LocalProcessTerminalView)
        let secondView = try XCTUnwrap(second.container.subviews.first as? LocalProcessTerminalView)
        XCTAssertTrue(window.firstResponder === firstView)
        func event(_ key: String, flags: NSEvent.ModifierFlags = .command,
                   repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                            characters: key, charactersIgnoringModifiers: key,
                            isARepeat: repeatKey, keyCode: 19)!
        }
        XCTAssertTrue(window.performKeyEquivalent(with: event("2", repeatKey: true)))
        XCTAssertTrue(workspace.active === first)
        XCTAssertFalse(first.container.performKeyEquivalent(with: event("2", flags: [.command, .shift])))
        window.simulatedKeyWindow = false
        XCTAssertFalse(first.container.performKeyEquivalent(with: event("2")))
        window.simulatedKeyWindow = true
        XCTAssertTrue(window.performKeyEquivalent(with: event("2")))
        XCTAssertTrue(workspace.active === second)
        first.container.removeFromSuperview()
        host.addSubview(second.container)
        XCTAssertTrue(window.firstResponder === secondView, "Focus must wait for the new tab to mount")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        host.addSubview(field)
        window.makeFirstResponder(field)
        XCTAssertTrue(window.performKeyEquivalent(with: event("2")))
        XCTAssertTrue(window.firstResponder === secondView, "Selecting the current tab restores focus")
        XCTAssertTrue(window.performKeyEquivalent(with: event("3")))
        XCTAssertTrue(workspace.active === second, "Missing slots do not change selection")
        // A superseded focus request must not steal focus on a later mount.
        first.container.removeFromSuperview()
        workspace.select(workspace.sessions[0].id)
        workspace.select(workspace.sessions[1].id)
        host.addSubview(first.container)
        XCTAssertTrue(window.firstResponder === secondView)
        for key in ["1", "2", "3"] {
            XCTAssertTrue(AppShortcut(key: key, flags: .command).isReserved)
        }
    }

    func testIndependentShellsSurviveSwitchingAndClosingAnotherTab() async throws {
        _ = NSApplication.shared
        let workspace = TerminalWorkspace()
        defer { workspace.stopAll() }
        let first = workspace.sessions[0]
        let second = try XCTUnwrap(workspace.add())
        let env = ["SHELL": "/bin/sh", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        first.controller.start(directory: "/tmp", environment: env, serial: "first")
        second.start(directory: NSHomeDirectory(), environment: env, serial: "second")
        let firstView = try XCTUnwrap(first.controller.container.subviews.first as? LocalProcessTerminalView)
        let secondView = try XCTUnwrap(second.container.subviews.first as? LocalProcessTerminalView)
        XCTAssertNotEqual(firstView.process.shellPid, secondView.process.shellPid)
        first.controller.send("printf 'background-tab-%s\\n' 'output'\r")
        for _ in 0..<5 {
            workspace.select(first.id)
            workspace.select(workspace.sessions[1].id)
        }
        for _ in 0..<50 {
            if String(decoding: firstView.getBufferAsData(), as: UTF8.self).contains("background-tab-output") { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(String(decoding: firstView.getBufferAsData(), as: UTF8.self).contains("background-tab-output"))
        XCTAssertEqual(first.controller.currentDirectory, "/tmp")
        XCTAssertEqual(second.currentDirectory, NSHomeDirectory())
        XCTAssertEqual(first.controller.launchedSerial, "first")
        workspace.close(workspace.selectedID)
        XCTAssertTrue(firstView.process.running)
        XCTAssertFalse(second.isRunning)
        XCTAssertTrue(workspace.active === first.controller)
    }

    func testCommandTRequiresTerminalFocusAndConsumesLimitAndRepeat() throws {
        _ = NSApplication.shared
        let workspace = TerminalWorkspace()
        workspace.maximumSessions = 3
        let controller = workspace.active
        let window = KeyboardWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { workspace.stopAll(); window.close() }
        window.contentView = NSHostingView(rootView: EmbeddedTerminalView(controller: controller))
        window.contentView?.layoutSubtreeIfNeeded()
        controller.start(directory: "/tmp",
                         environment: ["SHELL": "/bin/sh", "PATH": "/usr/bin:/bin"], serial: "")
        controller.container.onNewTerminal = { [weak workspace] in _ = workspace?.add() }
        controller.focus()
        XCTAssertTrue(window.isKeyWindow)
        func event(_ flags: NSEvent.ModifierFlags = .command, repeatKey: Bool = false, key: String = "t") -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                            characters: key, charactersIgnoringModifiers: key,
                            isARepeat: repeatKey, keyCode: key == "t" ? 17 : 2)!
        }
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event(key: "d")))
        XCTAssertEqual(workspace.sessions.count, 1)
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event([.command, .shift])))
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event([])))
        window.simulatedKeyWindow = false
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event()))
        window.simulatedKeyWindow = true
        XCTAssertTrue(controller.container.performKeyEquivalent(with: event(repeatKey: true)))
        XCTAssertEqual(workspace.sessions.count, 1)
        XCTAssertTrue(window.performKeyEquivalent(with: event()))
        XCTAssertEqual(workspace.sessions.count, 2)
        controller.focus()
        XCTAssertTrue(controller.container.performKeyEquivalent(with: event()))
        controller.focus()
        XCTAssertTrue(controller.container.performKeyEquivalent(with: event()))
        XCTAssertEqual(workspace.sessions.count, 3)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        controller.container.addSubview(field)
        window.makeFirstResponder(field)
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event()))
        XCTAssertEqual(workspace.sessions.count, 3)
    }

    func testCheckoutContextsAndConfigurableLimit() throws {
        _ = NSApplication.shared
        let suite = "adby-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let workspace = TerminalWorkspace(defaults: defaults)
        defer { workspace.stopAll(); defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(workspace.maximumSessions, TerminalWorkspace.defaultMaximumSessions)

        let primary = CheckoutContext(path: "/tmp/project", kind: .primary, branch: "main",
                                      head: nil, managed: false)
        let linked = CheckoutContext(path: "/tmp/worktree", kind: .linked, branch: "feature/login",
                                     head: nil, managed: true)
        workspace.configure(projectPath: primary.path)
        let first = workspace.sessions[0]
        XCTAssertEqual(first.context.kind, .primary)
        let controller = try XCTUnwrap(workspace.add(context: linked))
        XCTAssertEqual(workspace.context(for: controller)?.kind, .linked)
        XCTAssertEqual(workspace.activeContext?.branch, "feature/login")
        XCTAssertEqual(workspace.sessions.map(\.context.displayName), ["project", "feature/login"])

        workspace.maximumSessions = 1
        XCTAssertNil(workspace.add(context: linked), "Lowering the limit never closes existing tabs")
        XCTAssertEqual(workspace.sessions.count, 2)
        workspace.maximumSessions = 42
        XCTAssertEqual(workspace.maximumSessions, TerminalWorkspace.maximumSessionsRange.upperBound)
        XCTAssertEqual(defaults.integer(forKey: TerminalWorkspace.maximumSessionsKey), 8)
    }

    func testDirectoryContextCollapsesProjectAndReportsWorktreeTabs() throws {
        _ = NSApplication.shared
        let suite = "adby-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let workspace = TerminalWorkspace(defaults: defaults)
        defer { workspace.stopAll(); defaults.removePersistentDomain(forName: suite) }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let project = base.appendingPathComponent("Project")
        let worktree = base.appendingPathComponent("Feature")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let env = ["SHELL": "/bin/sh", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        let first = workspace.sessions[0]
        let second = try XCTUnwrap(workspace.add())
        let primary = CheckoutContext(path: project.path, kind: .primary, branch: "main",
                                      head: nil, managed: false)
        let linked = CheckoutContext(path: worktree.path, kind: .linked, branch: "feature/login",
                                     head: nil, managed: true)
        workspace.setContext(primary, for: first.id)
        workspace.setContext(linked, for: second)
        first.controller.start(directory: project.path, environment: env, serial: "")
        second.start(directory: worktree.path, environment: env, serial: "")

        let context = workspace.directoryContext(projectPath: project.path)
        XCTAssertEqual(context.choices.map(\.path), [project.path, worktree.path])
        XCTAssertEqual(context.choices.map(\.origin), [.project, .terminal])
        XCTAssertEqual(context.choices[1].tabNumber, 2)
        XCTAssertEqual(context.defaultChoice?.origin, .terminal)

        workspace.close(workspace.selectedID)
        let onlyProject = workspace.directoryContext(projectPath: project.path)
        XCTAssertEqual(onlyProject.choices.map(\.origin), [.project])
        XCTAssertFalse(onlyProject.isAmbiguous)
    }

    func testShellExitClosesTabsButPreservesLastExitedSessionAndRestart() async throws {
        _ = NSApplication.shared
        let workspace = TerminalWorkspace()
        defer { workspace.stopAll() }
        let first = workspace.sessions[0]
        let second = try XCTUnwrap(workspace.add())
        let third = try XCTUnwrap(workspace.add())
        let env = ["SHELL": "/bin/sh", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        for session in workspace.sessions {
            session.controller.start(directory: "/tmp", environment: env, serial: "")
        }
        func waitForExit(_ controller: EmbeddedTerminalController) async throws {
            for _ in 0..<150 {
                if !controller.isRunning { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTFail("Shell did not exit")
        }
        // A background exit must not change the selected tab.
        first.controller.send("exit\r")
        try await waitForExit(first.controller)
        XCTAssertEqual(workspace.sessions.count, 2)
        XCTAssertTrue(workspace.active === third)
        XCTAssertFalse(workspace.sessions.contains { $0.id == first.id })
        // Exiting the active tab selects its surviving neighbor.
        third.send("exit\r")
        try await waitForExit(third)
        XCTAssertEqual(workspace.sessions.count, 1)
        XCTAssertTrue(workspace.active === second)
        let lastView = try XCTUnwrap(second.container.subviews.first as? LocalProcessTerminalView)
        // A bare exit inherits the login profile's last status. Specify zero
        // without echoing the expected "exit 0" marker into the transcript.
        second.send("exit $((1 - 1))\r")
        try await waitForExit(second)
        XCTAssertEqual(second.state, .exited(0))
        XCTAssertEqual(workspace.sessions.count, 1)
        XCTAssertTrue(second.hasStarted)
        XCTAssertTrue(second.container.subviews.first === lastView)
        let finalScreen = String(decoding: lastView.getBufferAsData(), as: UTF8.self)
        XCTAssertTrue(finalScreen.contains("exit 0"), "Exit marker missing: " + String(finalScreen.suffix(300)))
        second.start(directory: "/tmp", environment: env, serial: "")
        XCTAssertTrue(second.isRunning)
        // Late callbacks from the previous shell must not close the restarted tab.
        _ = workspace.add()
        second.processTerminated(source: lastView, exitCode: 0)
        XCTAssertEqual(workspace.sessions.count, 2)
        XCTAssertTrue(second.isRunning)
        workspace.stopAll()
        XCTAssertEqual(workspace.sessions.count, 2, "Explicit stop is not a shell exit")
    }

    func testConfigureSwitchesRepositoryAndReloadsWorktrees() async throws {
        _ = NSApplication.shared
        func makeRepository(_ name: String) throws -> URL {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("adby-switch-\(name)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: root) }
            for args in [["init", "-q", "-b", "main"],
                         ["config", "user.name", "Adby Tests"],
                         ["config", "user.email", "adby@example.invalid"]] {
                let result = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                               environment: ProcessInfo.processInfo.environment, timeout: 20)
                XCTAssertEqual(result.0, 0)
            }
            try "base\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
            let add = CommandRunner.run("/usr/bin/git", ["-C", root.path, "add", "."],
                                        environment: ProcessInfo.processInfo.environment, timeout: 20)
            XCTAssertEqual(add.0, 0)
            let commit = CommandRunner.run("/usr/bin/git", ["-C", root.path, "commit", "-q", "-m", "fixture"],
                                           environment: ProcessInfo.processInfo.environment, timeout: 20)
            XCTAssertEqual(commit.0, 0)
            return root
        }
        let first = try makeRepository("first")
        let second = try makeRepository("second")
        let suite = "adby-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let workspace = TerminalWorkspace(defaults: defaults)
        defer { workspace.stopAll(); defaults.removePersistentDomain(forName: suite) }

        // The toolbar project can be a module inside the repository; worktrees
        // still belong to the repository root and the terminal stays in the module.
        let module = first.appendingPathComponent("Module")
        try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)

        workspace.configure(projectPath: module.path)
        for _ in 0..<100 {
            if workspace.worktrees.contains(where: { $0.branch == "main" }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(GitWorktrees.canonical(workspace.sessions[0].context.path),
                       GitWorktrees.canonical(module.path))
        XCTAssertEqual(GitWorktrees.canonical(workspace.repositoryRoot),
                       GitWorktrees.canonical(first.path))
        XCTAssertEqual(workspace.sessions[0].context.branch, "main")

        workspace.configure(projectPath: second.path)
        for _ in 0..<100 {
            if GitWorktrees.canonical(workspace.sessions[0].context.path) == GitWorktrees.canonical(second.path),
               workspace.worktrees.contains(where: {
                   GitWorktrees.canonical($0.path) == GitWorktrees.canonical(second.path)
               }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(GitWorktrees.canonical(workspace.sessions[0].context.path),
                       GitWorktrees.canonical(second.path), workspace.worktreeMessage)
        XCTAssertTrue(workspace.worktrees.contains(where: {
            GitWorktrees.canonical($0.path) == GitWorktrees.canonical(second.path)
        }), workspace.worktreeMessage)
    }
}
#endif
