#if os(macOS)
import Combine
import Foundation
import AdbyCore

/// App-level owner of the review → fix → /tap-check → verify loop.
///
/// The loop state used to be `@State` in `ReviewTab`, so switching the
/// inspector sidebar tab away (or closing the window that hosted it) silently
/// dropped a running "Send & Verify" wait: the /tap-check prompt never fired
/// and the annotation verification never ran. The coordinator lives for the
/// whole app session, so a staged run survives any view lifecycle. Decisions
/// come from `ReviewAgentLoopMachine`; this type only observes the ACP session,
/// mutates the staged run and drives the capture.
///
/// The ACP model and the device model are bound from the main window's
/// `onAppear` (see `AdbyApp`): creating them in the `App` init would move their
/// AppKit side effects ahead of application launch. Events only start flowing
/// after the agent finishes its first prompt, long after the window appeared.
@MainActor
final class ReviewAgentLoopCoordinator: ObservableObject {
    /// The staged run the agent prompt loop is waiting for.
    @Published private(set) var pending: ReviewAgentLoopMachine.Pending?
    /// Verification outcomes presented by the review tab's sheet. Kept here so
    /// a verification that finishes while the tab is closed still presents the
    /// sheet when the user returns to it.
    @Published var verification: VerificationPayload?
    @Published private(set) var isVerifying = false
    /// True while a "Check This Change" scan + send is in flight.
    @Published private(set) var isCheckingChange = false
    /// /tap-check outcome recovered from check-result.json (or the transcript
    /// fallback), presented by the review tab's gates panel.
    @Published private(set) var checkResult: AgentCheckResult?
    /// Outbox folder the result file was read from; nil for transcript
    /// fallbacks, which carry no file-relative paths.
    @Published private(set) var checkResultFolder: URL?
    /// Test seam: production polls 60 s every 2 s; tests shrink both.
    var resultPollWindow: Double = 60
    var resultPollInterval: Double = 2
    private var pollTask: Task<Void, Never>?

    private var model: AdbyModel?
    private var acp: ACPConnectionModel?

    /// Idempotent wiring from the main window; re-appearing windows and new
    /// WindowGroup instances call it again without restarting the wait.
    ///
    /// Prompt completions do not subscribe to the shared model here: with
    /// one conversation per checkout, every model (primary included)
    /// reports through `AgentSessionStore.onPromptCompleted`, which
    /// `AdbyApp` routes into `handlePromptCompleted(from:checkout:)`.
    func bind(model: AdbyModel, acp: ACPConnectionModel) {
        guard self.model == nil, self.acp == nil else { return }
        self.model = model
        self.acp = acp
    }

    /// Stages a "Send & Verify" run for the review prompt the user is about to
    /// send. Sending the review itself stays a user action in the composer.
    /// `checkoutPath` binds the run to the conversation that owns that
    /// checkout, so completions in other worktrees cannot advance it.
    func stageReviewVerification(marker: String, tapCheckCommand: String?,
                                 verifyAnnotations: Bool, annotationIDs: Set<String>,
                                 outboxFolder: String? = nil, checkoutPath: String? = nil) {
        stage(ReviewAgentLoopMachine.Pending(marker: marker, tapCheckCommand: tapCheckCommand,
                                             verifyAnnotations: verifyAnnotations,
                                             annotationIDs: annotationIDs,
                                             outboxFolder: outboxFolder,
                                             checkoutPath: checkoutPath))
    }

    /// Internal staging seam; also how tests stage an already-advanced run.
    /// A new run discards the previous check result.
    func stage(_ run: ReviewAgentLoopMachine.Pending) {
        pollTask?.cancel()
        checkResult = nil
        checkResultFolder = nil
        pending = run
    }

    /// "Check This Change": scans the session checkout for uncommitted edits and
    /// sends an automated verification prompt — clicking the button is the
    /// authorization, matching the mixed confirmation mode. `model` targets a
    /// specific checkout conversation (the agent window's active tab); the
    /// bound primary is the default. `root` overrides the session directory
    /// for tests.
    func checkThisChange(in model: ACPConnectionModel? = nil, root: String? = nil) async {
        guard let target = model ?? acp, !isCheckingChange else { return }
        let directory = root ?? target.sessionPath
        guard !directory.isEmpty else {
            target.appendNotice(L("The session directory does not exist."))
            return
        }
        isCheckingChange = true
        defer { isCheckingChange = false }
        let entries: [GitChanges.Entry]
        do {
            entries = try await Task.detached(priority: .utility) {
                try GitChanges.scan(roots: [directory], cancellation: CommandCancellation()).entries
            }.value
        } catch {
            target.appendNotice(error.localizedDescription)
            return
        }
        let command = target.advertisedCommand(prefix: "tap-check")?.name
        guard let prompt = ReviewAgentLoopMachine.changeCheckPrompt(command: command,
                                                                     changedFiles: entries.map(\.path)) else {
            target.appendNotice(L("No uncommitted changes were found in the session directory."))
            return
        }
        if command == nil {
            target.appendNotice(L("The /tap-check skill is not advertised by this agent; sending a plain verification prompt instead."))
        }
        guard target.sendAutomatedPrompt(prompt) else {
            target.appendNotice(L("The agent is not connected."))
            return
        }
    }

    /// A settled agent prompt; advances the staged run when the completion
    /// belongs to it. `source` is the conversation the completion came from
    /// (the store routes every conversation through here); `checkout` is that
    /// conversation's checkout, nil when the store has no entry for it yet.
    /// Nil `source` keeps the legacy meaning: the shared primary conversation.
    func handlePromptCompleted(from source: ACPConnectionModel? = nil, checkout: String? = nil) {
        guard let model, let pending else { return }
        let conversation = source ?? acp
        guard let conversation else { return }
        if let target = pending.checkoutPath {
            // Only the conversation the run was sent to can advance it; a
            // completion in any other checkout belongs to another task.
            let conversationCheckout = checkout.flatMap(AgentSessionStore.canonical)
                ?? AgentSessionStore.canonical(conversation.projectPath)
            guard conversationCheckout == target else { return }
        }
        let marker = pending.marker.trimmingCharacters(in: .whitespacesAndNewlines)
        let markerSent = conversation.transcript.contains { $0.kind == .user && $0.text.contains(marker) }
        let plan = ReviewAgentLoopMachine.plan(pending: pending,
                                               stopReason: conversation.lastPromptStopReason,
                                               errorText: conversation.errorText,
                                               markerSent: markerSent,
                                               deviceReady: model.isDeviceReady(model.deviceSerial(for: pending.checkoutPath)))
        // A run that just finished its /tap-check phase reports through the
        // contract file (or the transcript fallback). The recursive fallback
        // inside apply(.tapCheck) must not poll: that prompt never ran.
        if case .ended = plan, pending.phase == .tapCheck, let folder = pending.outboxFolder {
            apply(plan, conversation: conversation)
            pollCheckResult(folder: folder, conversation: conversation)
            return
        }
        apply(plan, conversation: conversation)
    }

    /// Waits for check-result.json in the outbox folder; falls back to the
    /// agent transcript when the file stays missing, or is unreadable or has a
    /// foreign schemaVersion.
    private func pollCheckResult(folder: String, conversation: ACPConnectionModel) {
        pollTask?.cancel()
        let folderURL = URL(fileURLWithPath: folder)
        let fileURL = folderURL.appendingPathComponent(AgentCheckResult.fileName)
        let interval = resultPollInterval
        let deadline = Date().addingTimeInterval(resultPollWindow)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let data = await Task.detached(priority: .utility) {
                    try? Data(contentsOf: fileURL)
                }.value
                if let data, let result = AgentCheckResult.parse(data: data) {
                    self?.checkResult = result
                    self?.checkResultFolder = folderURL
                    self?.model?.inspector.status = L("The /tap-check result was received.")
                    return
                }
                // Unreadable or an unsupported schemaVersion: do not wait out
                // the window for a file that will not become valid.
                if data != nil {
                    self?.finishWithTranscriptFallback(
                        status: L("check-result.json could not be parsed; the result was parsed from the agent's last reply."),
                        conversation: conversation)
                    return
                }
                guard Date() < deadline else { break }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            self?.finishWithTranscriptFallback(
                status: L("No check-result.json was found; the result was parsed from the agent's last reply."),
                conversation: conversation)
        }
    }

    private func finishWithTranscriptFallback(status: String, conversation: ACPConnectionModel?) {
        let replies = conversation?.transcript.filter { $0.kind == .assistant }.suffix(8).map(\.text) ?? []
        if let result = AgentCheckResult.fromTranscriptTail(replies) {
            checkResult = result
            checkResultFolder = nil
            model?.inspector.status = status
        } else {
            checkResult = nil
            checkResultFolder = nil
            model?.inspector.status = L("The agent did not report a check result in check-result.json or its reply.")
        }
    }

    /// Captures the page shown on the device and re-checks every annotation
    /// against its saved acceptance value. The automatic path passes the
    /// staged run's checkout so the capture runs on that checkout's device,
    /// whatever the toolbar currently shows; the manual button runs on the
    /// active device. Here a missing device is only a status, because the
    /// automatic path runs without a user gesture.
    func runVerification(checkout: String? = nil, annotationIDs: Set<String>? = nil) {
        guard !isVerifying else { return }
        guard let model else { return }
        let serial = model.deviceSerial(for: checkout)
        // Redirect the device-bound panels to the run's checkout first, so
        // the capture and the user's next manual re-check target the same
        // device. No-op when the active device already matches.
        model.activateDevice(serial)
        guard model.isDeviceReady(serial) else {
            model.inspector.status = L("Select an online device first")
            return
        }
        isVerifying = true
        Task { @MainActor in
            defer { self.isVerifying = false }
            await model.captureInspectorPage()
            guard model.inspector.isCapturing else {
                model.inspector.status = L("The re-check did not start; resolve the current save error and try again")
                return
            }
            var waited: Double = 0
            while model.inspector.isCapturing && waited < 60 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                waited += 0.2
            }
            guard !model.inspector.isCapturing else {
                model.inspector.status = L("The re-check timed out; capture the page again")
                return
            }
            let nodes = model.inspector.visibleNodes
            let density = model.inspector.density
            let session = model.inspector.review
            let outcomes = session.pages.flatMap { page in
                page.annotations.filter { annotationIDs?.contains($0.id) ?? true }.map {
                    ReviewVerification.verify($0, in: nodes, density: density,
                                              boundsKind: model.inspector.boundsKind,
                                              pageChanged: model.inspector.captureStability == .changed)
                }
            }
            self.verification = VerificationPayload(outcomes: outcomes, session: session)
        }
    }

    private func apply(_ plan: ReviewAgentLoopMachine.Plan, conversation: ACPConnectionModel) {
        switch plan {
        case .none:
            return
        case .expired:
            pending = nil
        case .abort(let status):
            pending = nil
            model?.inspector.status = status
        case .tapCheck(let prompt, let status, let fallback):
            if var next = pending {
                next.phase = .tapCheck
                pending = next
            }
            model?.inspector.status = status
            // The agent went away between the fix and the automated prompt:
            // fall through to the end of the loop, as the view-based loop did.
            let review = pending?.outboxFolder.map { URL(fileURLWithPath: $0).appendingPathComponent("review.md") }
            let request = prompt + (review.map { "\nReview: " + $0.path } ?? "")
            guard conversation.sendAutomatedPrompt(request, review: review) else {
                apply(fallback, conversation: conversation)
                return
            }
        case .ended(let status, let verify), .endedWithoutResult(let status, let verify):
            let checkout = pending?.checkoutPath
            let ids = pending?.annotationIDs
            pending = nil
            model?.inspector.status = status
            if verify, let model {
                guard model.selectedSerial == model.deviceSerial(for: checkout) else {
                    model.inspector.status = L("Device changed. Return to the review workspace and re-check manually.")
                    return
                }
                runVerification(checkout: checkout, annotationIDs: ids)
            }
        }
    }
}
#endif
