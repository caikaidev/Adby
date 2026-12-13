#if os(macOS)
import Foundation
import Darwin
import SwiftTerm
import AdbyCore

/// Live interactive Git commands, so quitting Adby can terminate a hook or the
/// agent it started even if the panel was dismissed.
enum HookProcessRegistry {
    private static let lock = NSLock()
    private final class WeakBox {
        weak var process: HookProcess?
        init(_ process: HookProcess) { self.process = process }
    }
    private static var processes: [ObjectIdentifier: WeakBox] = [:]

    static func register(_ process: HookProcess) {
        lock.lock()
        processes[ObjectIdentifier(process)] = WeakBox(process)
        lock.unlock()
    }

    static func unregister(_ process: HookProcess) {
        lock.lock()
        processes.removeValue(forKey: ObjectIdentifier(process))
        lock.unlock()
    }

    /// Synchronous so it can run from `applicationWillTerminate`.
    static func terminateAll() {
        lock.lock()
        let live = processes.values.compactMap(\.process)
        processes.removeAll()
        lock.unlock()
        for process in live { process.terminateForAppExit() }
    }
}

/// One Git write command attached to a pseudo terminal.
///
/// `LocalProcess` already owns the forkpty child, its output drain and its
/// SIGTERM escalation. This wrapper adds what the Git workflow needs: the
/// repository environment, a hard timeout, process-group cleanup and text
/// decoded for a native panel.
final class HookProcess: @unchecked Sendable, LocalProcessDelegate {
    struct Outcome: Sendable {
        let code: Int32
        let text: String
        let truncated: Bool
        let cancelled: Bool
        let timedOut: Bool
    }

    let repository: String
    private let environment: [String: String]
    private let ioQueue = DispatchQueue(label: "adby.git-hook-io")
    private let controlQueue = DispatchQueue(label: "adby.git-hook-control")
    private let lock = NSLock()
    private var process: LocalProcess?
    private var decoder = TerminalOutputDecoder()
    private var timeoutTimer: DispatchSourceTimer?
    private var cancelled = false
    private var timedOut = false
    private var finished = false
    private var lastOutput = 0.0
    private var notifyScheduled = false
    private let semaphore = DispatchSemaphore(value: 0)

    /// Called on the I/O queue, at most 20 times a second.
    var onOutput: (@Sendable (String, Bool) -> Void)?
    /// Called once, on the I/O queue, after the final output.
    var onExit: (@Sendable (Outcome) -> Void)?

    init(repository: String, environment: [String: String]) {
        self.repository = repository
        self.environment = environment
    }

    deinit { terminateForAppExit() }

    /// Blocks the calling worker queue until the process exits. UI state is
    /// delivered through `onOutput`/`onExit`; this return value feeds the
    /// existing `GitActions` result handling.
    func run(arguments: [String], timeout: TimeInterval) -> Outcome {
        let process = LocalProcess(delegate: self, dispatchQueue: ioQueue)
        lock.lock()
        self.process = process
        lock.unlock()
        HookProcessRegistry.register(self)

        var environment = self.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
                    "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_PREFIX"] {
            environment.removeValue(forKey: key)
        }
        // Never collect a password in this panel; SSH agent/keychain use still
        // works. The built-in editor cannot open over a private PTY.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_EDITOR"] = "/usr/bin/false"
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        if environment["LANG"]?.isEmpty ?? true { environment["LANG"] = "en_US.UTF-8" }
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + max(1, timeout))
        timer.setEventHandler { [weak self] in self?.expireTimeout() }
        timer.resume()
        lock.lock()
        timeoutTimer = timer
        lock.unlock()

        let command = ["--no-pager", "--literal-pathspecs", "-C", repository] + arguments
        process.startProcess(executable: "/usr/bin/git", args: command,
                             environment: environment.map { "\($0.key)=\($0.value)" },
                             currentDirectory: repository)

        // The process itself owns the timeout. This is only a last-resort
        // release if SwiftTerm never delivers a termination callback.
        if semaphore.wait(timeout: .now() + timeout + 15) == .timedOut {
            expireTimeout()
            return Outcome(code: 124, text: snapshot().0, truncated: snapshot().1,
                           cancelled: false, timedOut: true)
        }
        lock.lock()
        let outcome = finalOutcome
        lock.unlock()
        return outcome ?? Outcome(code: 1, text: snapshot().0, truncated: snapshot().1,
                                  cancelled: false, timedOut: false)
    }

    private var finalOutcome: Outcome?

    func send(_ text: String) {
        lock.lock()
        let process = self.process
        lock.unlock()
        guard let process else { return }
        process.send(data: ArraySlice(Array(text.utf8)))
    }

    func stop() {
        lock.lock()
        cancelled = true
        let process = self.process
        let pid = process?.shellPid ?? 0
        lock.unlock()
        signalGroup(pid, SIGTERM)
        process?.terminate()
        signalGroupLater(pid)
    }

    /// Quitting the app cannot wait for a graceful hook shutdown.
    func terminateForAppExit() {
        lock.lock()
        let process = self.process
        let pid = process?.shellPid ?? 0
        let done = finished
        lock.unlock()
        guard !done else { return }
        signalGroup(pid, SIGKILL)
        process?.terminate()
    }

    private func expireTimeout() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        timedOut = true
        let process = self.process
        let pid = process?.shellPid ?? 0
        lock.unlock()
        signalGroup(pid, SIGTERM)
        process?.terminate()
        signalGroupLater(pid, escalate: true)
    }

    private func signalGroup(_ pid: pid_t, _ signal: Int32) {
        guard pid > 0 else { return }
        // forkpty makes the child a session leader, so its group contains the
        // hook and anything the hook started.
        kill(-pid, signal)
    }

    private func signalGroupLater(_ pid: pid_t, escalate: Bool = false) {
        guard pid > 0 else { return }
        controlQueue.asyncAfter(deadline: .now() + (escalate ? 1.0 : 2.0)) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let done = self.finished
            self.lock.unlock()
            // The PID must still be ours; never signal a reused identifier.
            guard !done, kill(-pid, 0) == 0 else { return }
            kill(-pid, SIGKILL)
        }
    }

    private func snapshot() -> (String, Bool) {
        lock.lock()
        let text = decoder.text
        let truncated = decoder.truncated
        lock.unlock()
        return (text, truncated)
    }

    private func finish(code: Int32) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        timeoutTimer?.cancel()
        timeoutTimer = nil
        let text = decoder.text
        let truncated = decoder.truncated
        let outcome = Outcome(code: timedOut ? 124 : (cancelled ? 130 : code),
                              text: text, truncated: truncated,
                              cancelled: cancelled, timedOut: timedOut)
        finalOutcome = outcome
        lock.unlock()
        HookProcessRegistry.unregister(self)
        onOutput?(text, truncated)
        onExit?(outcome)
        semaphore.signal()
    }

    // MARK: LocalProcessDelegate

    func dataReceived(slice: ArraySlice<UInt8>) {
        lock.lock()
        decoder.append(Data(slice))
        let now = ProcessInfo.processInfo.systemUptime
        let immediate = now - lastOutput >= 0.05
        let alreadyScheduled = notifyScheduled
        if immediate {
            lastOutput = now
            notifyScheduled = false
        } else if !alreadyScheduled {
            notifyScheduled = true
        }
        let text = decoder.text
        let truncated = decoder.truncated
        lock.unlock()
        if immediate {
            onOutput?(text, truncated)
        } else if !alreadyScheduled {
            // Small chunks commonly arrive inside one 50 ms window. A trailing
            // chunk may be the only one containing the prompt, so always flush
            // the latest snapshot instead of dropping throttled updates.
            controlQueue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.flushOutput()
            }
        }
    }

    private func flushOutput() {
        lock.lock()
        guard !finished else {
            notifyScheduled = false
            lock.unlock()
            return
        }
        notifyScheduled = false
        lastOutput = ProcessInfo.processInfo.systemUptime
        let text = decoder.text
        let truncated = decoder.truncated
        lock.unlock()
        onOutput?(text, truncated)
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        finish(code: Int32(exitCode ?? 1))
    }

    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        lock.lock()
        decoder.append(Data(("\n" + L("Failed to launch %@: %@", "git", String(describing: error)) + "\n").utf8))
        lock.unlock()
        finish(code: 127)
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: 40, ws_col: 200, ws_xpixel: 0, ws_ypixel: 0)
    }
}
#endif
