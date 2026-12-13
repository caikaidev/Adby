#if os(macOS)
import Foundation
import SwiftUI
import AdbyCore

/// A Git write that may ask the user a question. The PTY execution happens on a
/// worker queue; this object owns only presentation state and the input pipe.
@MainActor
final class HookReviewSession: ObservableObject, Identifiable {
    enum Purpose: Equatable, Sendable {
        case commit, push

        var title: String { self == .push ? L("Pre-push Review") : L("Pre-commit Check") }
        var allowTitle: String { self == .push ? L("Allow Push (Y)") : L("Allow Commit (Y)") }
        var denyTitle: String { self == .push ? L("Reject Push (N)") : L("Reject Commit (N)") }
        var succeededTitle: String { self == .push ? L("Push succeeded.") : L("Commit succeeded.") }
    }

    let id = UUID()
    nonisolated let purpose: Purpose
    nonisolated let repository: String
    nonisolated let detail: String
    nonisolated private let environment: [String: String]

    @Published private(set) var output = ""
    @Published private(set) var truncated = false
    @Published private(set) var prompt: HookPromptDetector.Kind?
    @Published private(set) var isRunning = true
    @Published private(set) var isStopping = false
    @Published var isPresented = false
    @Published private(set) var lastAnswer: String?
    @Published private(set) var result: GitActions.Result?
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var idleSeconds: TimeInterval = 0
    @Published private(set) var wasStopped = false
    @Published private(set) var wasTimedOut = false

    private let box = ProcessBox()
    private var startedAt = Date()
    private var lastOutputAt = Date()
    private var timer: Timer?
    private var presentedOnCreation = false

    init(purpose: Purpose, repository: String, detail: String, environment: [String: String]) {
        self.purpose = purpose
        self.repository = repository
        self.detail = detail
        // Preview fixtures and tests may not have a terminal environment yet;
        // never launch a hook with an empty environment.
        if environment.isEmpty {
            var fallback = ProcessInfo.processInfo.environment
            fallback["PATH"] = PageInspectorModel.augmentedPATH(environment: fallback)
            self.environment = fallback
        } else {
            self.environment = environment
        }
        startedAt = Date()
        lastOutputAt = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    deinit { timer?.invalidate() }

    func presentImmediately() {
        presentedOnCreation = true
        isPresented = true
    }

    var canAnswer: Bool {
        guard isRunning, !isStopping, prompt != .credential, !answered else { return false }
        return prompt != nil || idleSeconds >= 0.8
    }
    var answered: Bool { lastAnswer != nil }
    var wasDeclined: Bool { lastAnswer?.lowercased().hasPrefix("n") == true }
    var succeeded: Bool { result?.succeeded == true }

    func allow() { send("y") }
    func deny() { send("n") }

    func send(_ answer: String) {
        guard isRunning, !isStopping, !answer.isEmpty else { return }
        box.send(answer + "\n")
        lastAnswer = answer
        idleSeconds = 0
    }

    func sendCustom(_ answer: String) {
        let value = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        send(value)
    }

    func stop() {
        guard isRunning, !isStopping else { return }
        isStopping = true
        box.stop()
    }

    /// Runs on the Git action queue. Git passes the exact argv it wants, so the
    /// interactive path cannot drift from the captured path.
    nonisolated func execute(_ requestedRepository: String, arguments: [String],
                             timeout: TimeInterval) -> (Int32, String) {
        let process = HookProcess(repository: requestedRepository, environment: environment)
        box.update(process)
        if box.isStopRequested {
            process.stop()
        }
        process.onOutput = { [weak self] text, truncated in
            Task { @MainActor in self?.applyOutput(text, truncated) }
        }
        process.onExit = { [weak self] outcome in
            Task { @MainActor in self?.applyExit(outcome) }
        }
        let outcome = process.run(arguments: arguments, timeout: timeout)
        box.update(nil)
        return (outcome.code, outcome.text)
    }

    func complete(_ result: GitActions.Result) {
        self.result = result
        isRunning = false
        isStopping = false
        prompt = nil
        tick()
        timer?.invalidate()
        timer = nil
        // A commit panel opens only when the user is needed or the hook failed.
        // Push is already a deliberate foreground action.
        if presentedOnCreation || (!result.succeeded && !output.isEmpty) { isPresented = true }
    }

    private func applyOutput(_ text: String, _ truncated: Bool) {
        guard isRunning else { return }
        output = text
        self.truncated = truncated
        lastOutputAt = Date()
        idleSeconds = 0
        detectPrompt()
    }

    private func applyExit(_ outcome: HookProcess.Outcome) {
        output = outcome.text
        truncated = outcome.truncated
        wasStopped = outcome.cancelled
        wasTimedOut = outcome.timedOut
        isStopping = outcome.cancelled || outcome.timedOut
        detectPrompt()
    }

    private func detectPrompt() {
        // A late delivery must not reopen a panel after the action completed.
        guard isRunning else { return }
        let detected = HookPromptDetector.detect(output)
        if detected != prompt { prompt = detected }
        // Credentials are terminal-only. Surface the explanation as soon as the
        // prompt appears instead of letting the push appear to hang.
        if detected == .credential, !isPresented { isPresented = true }
        // Any prompt must come to the front. A known local pre-push hook is
        // already presented; an external/unknown hook is opened here on demand.
        if detected != nil, isRunning, !isPresented { isPresented = true }
    }

    private func tick() {
        elapsed = Date().timeIntervalSince(startedAt)
        idleSeconds = Date().timeIntervalSince(lastOutputAt)
    }

    /// The PTY is owned on the Git queue, but the UI still needs to answer and
    /// stop it without touching MainActor state from that queue.
    private final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: HookProcess?
        private var stopRequested = false

        func update(_ process: HookProcess?) {
            lock.lock()
            self.process = process
            lock.unlock()
        }

        var isStopRequested: Bool {
            lock.lock(); defer { lock.unlock() }
            return stopRequested
        }

        func send(_ text: String) {
            lock.lock()
            let process = self.process
            lock.unlock()
            process?.send(text)
        }

        func stop() {
            lock.lock()
            stopRequested = true
            let process = self.process
            lock.unlock()
            process?.stop()
        }
    }
}
#endif
