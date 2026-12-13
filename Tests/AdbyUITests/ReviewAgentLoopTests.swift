#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class ReviewAgentLoopTests: XCTestCase {
    // MARK: - Machine

    private func pending(phase: ReviewAgentLoopMachine.Pending.Phase = .fix,
                          command: String? = "tap-check",
                          verify: Bool = true,
                          created: Date = Date()) -> ReviewAgentLoopMachine.Pending {
        ReviewAgentLoopMachine.Pending(marker: "review tail", tapCheckCommand: command,
                                        verifyAnnotations: verify, annotationIDs: ["a1"],
                                        createdAt: created)
            .withPhase(phase)
    }

    private func plan(_ pending: ReviewAgentLoopMachine.Pending?, now: Date = Date(),
                      stopReason: String? = nil, errorText: String? = nil,
                      markerSent: Bool = true, deviceReady: Bool = true) -> ReviewAgentLoopMachine.Plan {
        ReviewAgentLoopMachine.plan(pending: pending, now: now, stopReason: stopReason,
                                    errorText: errorText, markerSent: markerSent,
                                    deviceReady: deviceReady)
    }

    func testNoStagedRunDoesNothing() {
        XCTAssertEqual(plan(nil), .none)
    }

    func testStaleRunIsDroppedSilently() {
        let old = pending(created: Date().addingTimeInterval(-46 * 60))
        XCTAssertEqual(plan(old), .expired)
    }

    func testRunAtHorizonBoundaryStillAdvances() {
        let stillLive = pending(created: Date().addingTimeInterval(-44 * 60))
        XCTAssertEqual(plan(stillLive), .tapCheck(
            prompt: ReviewAgentLoopMachine.tapCheckPrompt(command: "tap-check"),
            status: L("The agent finished the fix; running /%@ to verify it…", "tap-check"),
            fallback: .ended(status: L("The agent finished; capturing the current page and verifying annotations…"),
                             verify: true)))
    }

    func testCancelledPromptAbortsTheRun() {
        XCTAssertEqual(plan(pending(), stopReason: "cancelled"),
                       .abort(status: L("The agent did not finish the fix; automatic verification was skipped.")))
    }

    func testErroredPromptAbortsTheRun() {
        XCTAssertEqual(plan(pending(), errorText: "connection reset"),
                       .abort(status: L("The agent did not finish the fix; automatic verification was skipped.")))
    }

    func testCompletionWithoutTheStagedPromptKeepsWaiting() {
        // A prompt that finished before the review was sent belongs to another
        // conversation; the staged run must survive it untouched.
        XCTAssertEqual(plan(pending(), markerSent: false), .none)
    }

    func testFixCompletionAdvancesToTapCheck() {
        XCTAssertEqual(plan(pending()), .tapCheck(
            prompt: ReviewAgentLoopMachine.tapCheckPrompt(command: "tap-check"),
            status: L("The agent finished the fix; running /%@ to verify it…", "tap-check"),
            fallback: .ended(status: L("The agent finished; capturing the current page and verifying annotations…"),
                             verify: true)))
    }

    func testFixCompletionWithoutDeviceDefersVerification() {
        XCTAssertEqual(plan(pending(), deviceReady: false), .tapCheck(
            prompt: ReviewAgentLoopMachine.tapCheckPrompt(command: "tap-check"),
            status: L("The agent finished the fix; running /%@ to verify it…", "tap-check"),
            fallback: .ended(status: L("The agent finished the fix; select an online device and run Verify Fixes."),
                             verify: false)))
    }

    func testFixCompletionWithoutAdvertisedCommandSkipsTapCheck() {
        XCTAssertEqual(plan(pending(command: nil)), .ended(
            status: L("The agent finished; capturing the current page and verifying annotations…"), verify: true))
    }

    func testTapCheckCompletionRunsAnnotationVerification() {
        XCTAssertEqual(plan(pending(phase: .tapCheck)), .ended(
            status: L("The agent finished; capturing the current page and verifying annotations…"), verify: true))
    }

    /// The agent's internal error during /tap-check (after the fix completed)
    /// must not throw away the run: annotations are still verified on device.
    func testErroredTapCheckStillVerifiesOnDevice() {
        XCTAssertEqual(plan(pending(phase: .tapCheck), errorText: "[-32603] Internal error"),
                       .endedWithoutResult(
            status: L("The /tap-check run did not finish; capturing the current page and verifying annotations instead."),
            verify: true))
    }

    /// Same for a user-cancelled /tap-check: the fix stands, the loop falls
    /// through to its device-side end.
    func testCancelledTapCheckStillVerifiesOnDevice() {
        XCTAssertEqual(plan(pending(phase: .tapCheck), stopReason: "cancelled"),
                       .endedWithoutResult(
            status: L("The /tap-check run did not finish; capturing the current page and verifying annotations instead."),
            verify: true))
    }

    func testErroredTapCheckWithoutDeviceDefersVerification() {
        XCTAssertEqual(plan(pending(phase: .tapCheck), errorText: "terminated", deviceReady: false),
                       .endedWithoutResult(
            status: L("The /tap-check run did not finish; select an online device and run Verify Fixes."),
            verify: false))
    }

    func testErroredTapCheckWithoutVerificationRequestReportsResultOnly() {
        XCTAssertEqual(plan(pending(phase: .tapCheck, verify: false), errorText: "terminated"),
                       .endedWithoutResult(
            status: L("The /tap-check run did not finish; review the fix above."),
            verify: false))
    }

    func testCompletionWithoutVerificationRequestReportsResultOnly() {
        // The fix phase still plans the tap-check when a command is advertised;
        // "no verification" only changes the end of the loop: the fallback and
        // the follow-up completion report the result without a capture.
        let fixResult = plan(pending(verify: false))
        XCTAssertEqual(fixResult, .tapCheck(
            prompt: ReviewAgentLoopMachine.tapCheckPrompt(command: "tap-check"),
            status: L("The agent finished the fix; running /%@ to verify it…", "tap-check"),
            fallback: .ended(status: L("The agent finished the fix. Review the /tap-check result above."),
                             verify: false)))
        XCTAssertEqual(plan(pending(phase: .tapCheck, verify: false)), .ended(
            status: L("The agent finished the fix. Review the /tap-check result above."), verify: false))
    }

    func testTapCheckPromptAddressesTheAdvertisedCommand() {
        XCTAssertTrue(ReviewAgentLoopMachine.tapCheckPrompt(command: "tap-check")
            .hasPrefix("/tap-check "))
        XCTAssertFalse(ReviewAgentLoopMachine.tapCheckPrompt(command: "check")
            .hasPrefix("/tap-check "))
    }

    func testChangeCheckPromptUsesAdvertisedCommandAndDedupesPaths() throws {
        let prompt = try XCTUnwrap(ReviewAgentLoopMachine.changeCheckPrompt(
            command: "tap-check", changedFiles: ["Adby.kt", "Main.kt", "Adby.kt"]))
        XCTAssertTrue(prompt.hasPrefix("/tap-check "))
        XCTAssertTrue(prompt.contains("Adby.kt"))
        XCTAssertTrue(prompt.contains("Main.kt"))
        XCTAssertEqual(prompt.components(separatedBy: "Adby.kt").count - 1, 1,
                       "the same file staged and unstaged must not be listed twice")
    }

    func testChangeCheckPromptFallsBackToPlainVerificationWithoutCommand() throws {
        let prompt = try XCTUnwrap(ReviewAgentLoopMachine.changeCheckPrompt(
            command: nil, changedFiles: ["Adby.kt"]))
        XCTAssertFalse(prompt.hasPrefix("/"))
        XCTAssertTrue(prompt.contains("Adby.kt"))
    }

    func testChangeCheckPromptCapsLargeFileLists() throws {
        let files = (0..<35).map { "File\($0).kt" }
        let prompt = try XCTUnwrap(ReviewAgentLoopMachine.changeCheckPrompt(
            command: "tap-check", changedFiles: files))
        XCTAssertTrue(prompt.contains("File29.kt"))
        XCTAssertFalse(prompt.contains("File30.kt"), "at most 30 files are listed")
        XCTAssertTrue(prompt.contains("另外 5 个"), "the tail beyond the cap is summarized")
    }

    func testChangeCheckPromptSkipsEmptyChangeList() {
        XCTAssertNil(ReviewAgentLoopMachine.changeCheckPrompt(command: "tap-check", changedFiles: []))
    }

    // MARK: - Coordinator wiring

    private func makeModel() throws -> (model: AdbyModel, defaults: UserDefaults, suite: String, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ReviewAgentLoopTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = AdbyModel(reviewRepository: ReviewRepository(root: root),
                              defaults: defaults, monitorsDevices: false)
        return (model, defaults, suite, root)
    }

    /// Bind, staging and completion handling against the real models; no agent
    /// session is connected, so a completion without the staged prompt keeps
    /// the staged run waiting.
    func testCoordinatorStagesAndKeepsWaitingWithoutMarker() throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        loop.bind(model: model, acp: acp) // idempotent: binding twice must not double-subscribe

        loop.stageReviewVerification(marker: "review tail", tapCheckCommand: "tap-check",
                                     verifyAnnotations: true, annotationIDs: ["a1"])
        let staged = try XCTUnwrap(loop.pending)
        XCTAssertEqual(staged.phase, .fix)
        XCTAssertEqual(staged.tapCheckCommand, "tap-check")

        loop.handlePromptCompleted()
        XCTAssertNotNil(loop.pending, "a completion without the staged prompt must not consume the staged run")
        XCTAssertFalse(loop.isVerifying)

        // No device is connected, so the automatic verification path reports a
        // status instead of starting a capture.
        loop.runVerification()
        XCTAssertEqual(model.inspector.status, L("Select an online device first"))
        XCTAssertFalse(loop.isVerifying)
        XCTAssertNil(loop.verification)
    }

    /// The staged prompt's user row is in the transcript and no verification was
    /// requested, so the settled prompt ends the run with the result-only status.
    func testCoordinatorConsumesMarkerAndEndsRun() throws {
        let (model, defaults, suite, root) = try makeModel()
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let acp = ACPConnectionModel(defaults: defaults)
        acp.appendUserFromAgent("review head … review tail")
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        loop.stageReviewVerification(marker: "review tail", tapCheckCommand: nil,
                                     verifyAnnotations: false, annotationIDs: [])
        XCTAssertNotNil(loop.pending)

        loop.handlePromptCompleted()
        XCTAssertNil(loop.pending, "verifyAnnotations false ends the run without a capture")
        XCTAssertEqual(model.inspector.status,
                       L("The agent finished the fix. Review the /tap-check result above."))
        XCTAssertFalse(loop.isVerifying)
    }

    /// The fix finished but the agent cannot take the automated /tap-check
    /// prompt (no session), so the loop falls through to its end — the same
    /// fallthrough the view-based loop had — and defers verification because
    /// no device is bound.
    func testCoordinatorTapCheckSendFailureFallsThrough() throws {
        let (model, defaults, suite, root) = try makeModel()
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let acp = ACPConnectionModel(defaults: defaults)
        acp.appendUserFromAgent("review head … review tail")
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        loop.stageReviewVerification(marker: "review tail", tapCheckCommand: "tap-check",
                                     verifyAnnotations: true, annotationIDs: ["a1"])

        loop.handlePromptCompleted()
        XCTAssertNil(loop.pending, "the failed automated send falls through to the end of the loop")
        XCTAssertEqual(model.inspector.status,
                       L("The agent finished the fix; select an online device and run Verify Fixes."))
        XCTAssertFalse(loop.isVerifying)
    }

    /// A run staged for a worktree checkout advances only when that
    /// checkout's conversation settles; completions elsewhere keep it
    /// waiting, exactly like a completion without the staged prompt.
    func testCheckoutBoundRunAdvancesOnlyFromItsConversation() throws {
        let (model, defaults, suite, root) = try makeModel()
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let acp = ACPConnectionModel(defaults: defaults)
        let worktreeConversation = ACPConnectionModel(defaults: defaults)
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        loop.stageReviewVerification(marker: "review tail", tapCheckCommand: nil,
                                      verifyAnnotations: false, annotationIDs: [],
                                      checkoutPath: "/worktrees/fix")
        XCTAssertNotNil(loop.pending)

        // The primary conversation carries the marker, but the run is not its.
        acp.appendUserFromAgent("review head … review tail")
        loop.handlePromptCompleted()
        XCTAssertNotNil(loop.pending, "a foreign conversation cannot advance the run")

        // Another worktree's completion is foreign as well.
        loop.handlePromptCompleted(from: worktreeConversation, checkout: "/worktrees/other")
        XCTAssertNotNil(loop.pending)

        // The conversation the run was sent to settles: marker found, run ends.
        worktreeConversation.appendUserFromAgent("review head … review tail")
        loop.handlePromptCompleted(from: worktreeConversation, checkout: "/worktrees/fix")
        XCTAssertNil(loop.pending)
        XCTAssertEqual(model.inspector.status,
                       L("The agent finished the fix. Review the /tap-check result above."))
    }

    /// The automatic verification capture redirects the active device to the
    /// one bound to the staged run's checkout, whatever the toolbar shows.
    func testRunVerificationSwitchesToTheCheckoutDevice() throws {
        let (model, defaults, suite, root) = try makeModel()
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let worktree = root.appendingPathComponent("wt", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let checkout = GitWorktrees.canonical(worktree.path) ?? worktree.path
        defaults.set("wt-device", forKey: "adby.device.\(checkout)")
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: ACPConnectionModel(defaults: defaults))

        loop.runVerification(checkout: checkout)
        XCTAssertEqual(model.selectedSerial, "wt-device",
                       "the capture must run on the device bound to the run's checkout")
        XCTAssertEqual(model.inspector.status, L("Select an online device first"))
        XCTAssertFalse(loop.isVerifying)

        // The manual path keeps the active device (none here): no redirect.
        loop.runVerification()
        XCTAssertEqual(model.selectedSerial, "wt-device")
    }

    // MARK: - Check This Change

    /// Minimal git fixture: an initialized repository with one committed file
    /// (identity flags keep it independent of the host's git config).
    private func gitRepository(changed: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-checkchange-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let git = { (args: [String]) throws in
            let result = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                           environment: ProcessInfo.processInfo.environment, timeout: 10)
            guard result.0 == 0 else { throw NSError(domain: "git", code: Int(result.0)) }
        }
        try git(["init", "-q", "-b", "main"])
        try "one\n".write(to: root.appendingPathComponent("Example.kt"),
                          atomically: true, encoding: .utf8)
        try git(["add", "."])
        try git(["-c", "user.email=adby@test", "-c", "user.name=Adby",
                 "commit", "-q", "-m", "fixture"])
        if changed {
            try "one changed\n".write(to: root.appendingPathComponent("Example.kt"),
                                      atomically: true, encoding: .utf8)
        }
        return root
    }

    /// A clean worktree has nothing to verify: the button reports it and sends
    /// nothing.
    func testCheckThisChangeReportsCleanWorktree() async throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        let repository = try gitRepository(changed: false)
        XCTAssertEqual(acp.transcript.count, 0)

        await loop.checkThisChange(root: repository.path)
        XCTAssertFalse(loop.isCheckingChange)
        XCTAssertEqual(acp.transcript.last?.text,
                       L("No uncommitted changes were found in the session directory."))
    }

    /// Uncommitted edits are found, but no agent session is connected: the
    /// coordinator explains the missing tap-check fallback first and then the
    /// failed send, both as transcript notices.
    func testCheckThisChangeExplainsFallbackAndSendFailure() async throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        let repository = try gitRepository(changed: true)

        await loop.checkThisChange(root: repository.path)
        XCTAssertFalse(loop.isCheckingChange)
        XCTAssertEqual(acp.transcript.count, 2)
        XCTAssertEqual(acp.transcript.first?.text,
                       L("The /tap-check skill is not advertised by this agent; sending a plain verification prompt instead."))
        XCTAssertEqual(acp.transcript.last?.text, L("The agent is not connected."))
    }

    /// Without a session directory there is nothing to scan; the default root
    /// comes from the unconnected session, which is empty.
    func testCheckThisChangeWithoutSessionDirectoryReportsIt() async throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)

        await loop.checkThisChange()
        XCTAssertEqual(acp.transcript.last?.text, L("The session directory does not exist."))
    }

    // MARK: - check-result.json

    /// Writes a valid v1 result file into a fixture outbox folder.
    private func outboxFixture(resultJSON: String?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-checkresult-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        if let resultJSON {
            try Data(resultJSON.utf8).write(to: folder.appendingPathComponent(AgentCheckResult.fileName))
        }
        return folder
    }

    private let validResultJSON = """
        {"schemaVersion":1,"verdict":"fixed",
         "gates":[{"name":"target","state":"passed"},
                  {"name":"existing_tests","state":"passed"},
                  {"name":"regression","state":"passed"}],
         "redReproduction":true,"summary":"all gates passed"}
        """

    /// Stages a run that already finished its fix phase, so the settled prompt
    /// ends the loop and the coordinator polls the outbox for the contract file.
    private func stageCompletedTapCheck(_ loop: ReviewAgentLoopCoordinator, folder: URL,
                                        verify: Bool = false) {
        var run = pending(verify: verify)
        run.outboxFolder = folder.path
        loop.stage(run.withPhase(.tapCheck))
    }

    /// Waits (bounded) for an async condition of the coordinator's poll.
    @discardableResult
    private func waitFor(_ condition: () -> Bool, timeout: Double = 3) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    /// A pre-written contract file is picked up as soon as the /tap-check run
    /// ends, published with its folder for the gates panel.
    func testCoordinatorReadsContractResultAfterTapCheck() async throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let folder = try outboxFixture(resultJSON: validResultJSON)
        acp.appendUserFromAgent("review head … review tail")
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        stageCompletedTapCheck(loop, folder: folder)

        loop.handlePromptCompleted()
        XCTAssertNil(loop.pending, "the tap-check phase ends the run")
        let published = await waitFor { loop.checkResult != nil }
        XCTAssertTrue(published, "the poll should publish the file result")
        let result = try XCTUnwrap(loop.checkResult)
        XCTAssertEqual(result.verdict, "fixed")
        XCTAssertFalse(result.fromTranscript)
        XCTAssertEqual(result.gates.count, 3)
        XCTAssertEqual(loop.checkResultFolder, folder)
        XCTAssertEqual(model.inspector.status, L("The /tap-check result was received."))
    }

    /// The file never appears: after the (shrunk) window the coordinator falls
    /// back to the verdict in the agent's last assistant reply.
    func testCoordinatorFallsBackToTranscriptWhenResultFileIsMissing() async throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let folder = try outboxFixture(resultJSON: nil)
        acp.appendUserFromAgent("review head … review tail")
        acp.appendAssistantFromAgent("Verification finished.\nVERDICT: NOT_REPRODUCED — the failure never appears.")
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        loop.resultPollWindow = 0.2
        loop.resultPollInterval = 0.05
        stageCompletedTapCheck(loop, folder: folder)

        loop.handlePromptCompleted()
        let fellBack = await waitFor { loop.checkResult?.fromTranscript == true }
        XCTAssertTrue(fellBack, "the missing file should time out into the transcript fallback")
        let result = try XCTUnwrap(loop.checkResult)
        XCTAssertEqual(result.verdict, "not_reproduced")
        XCTAssertNil(loop.checkResultFolder, "a transcript fallback carries no file-relative paths")
        XCTAssertEqual(model.inspector.status,
                       L("No check-result.json was found; the result was parsed from the agent's last reply."))
    }

    /// The file exists but is unreadable: the fallback runs immediately and,
    /// with no verdict in the transcript either, only the status remains.
    func testCoordinatorUnreadableResultFileFallsBackImmediately() async throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let folder = try outboxFixture(resultJSON: "{not json")
        acp.appendUserFromAgent("review head … review tail")
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        stageCompletedTapCheck(loop, folder: folder)

        loop.handlePromptCompleted()
        let finalStatus = L("The agent did not report a check result in check-result.json or its reply.")
        let fellBack = await waitFor { model.inspector.status == finalStatus }
        XCTAssertTrue(fellBack, "an unreadable file should fall back at once")
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(loop.checkResult, "no verdict anywhere means no panel, only a status")
        XCTAssertNil(loop.checkResultFolder)
    }

    /// Staging the next run discards the previous result and stops its poll.
    func testStagingClearsPreviousCheckResult() async throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let folder = try outboxFixture(resultJSON: validResultJSON)
        acp.appendUserFromAgent("review head … review tail")
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        stageCompletedTapCheck(loop, folder: folder)
        loop.handlePromptCompleted()
        let published = await waitFor { loop.checkResult != nil }
        XCTAssertTrue(published)
        XCTAssertNotNil(loop.checkResult)

        loop.stageReviewVerification(marker: "another review", tapCheckCommand: nil,
                                     verifyAnnotations: false, annotationIDs: [])
        XCTAssertNil(loop.checkResult, "a new run clears the gates panel")
        XCTAssertNil(loop.checkResultFolder)
    }

    /// The agent's internal error during the automated /tap-check ends the
    /// run with the interrupted status, never polls the outbox for a result
    /// file (none can exist) and still clears the staged run.
    func testCoordinatorInterruptedTapCheckSkipsResultPolling() async throws {
        let (model, defaults, suite, root) = try makeModel()
        let acp = ACPConnectionModel(defaults: defaults)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let folder = try outboxFixture(resultJSON: nil)
        acp.appendUserFromAgent("review head … review tail")
        let loop = ReviewAgentLoopCoordinator()
        loop.bind(model: model, acp: acp)
        loop.resultPollWindow = 0.2
        loop.resultPollInterval = 0.05
        stageCompletedTapCheck(loop, folder: folder, verify: false)
        acp.simulatePromptOutcome(stopReason: nil, errorText: "[-32603] Internal error")

        loop.handlePromptCompleted()
        XCTAssertNil(loop.pending, "the fix finished; only the /tap-check was interrupted")
        XCTAssertEqual(model.inspector.status,
                       L("The /tap-check run did not finish; review the fix above."))
        // A poll with the shrunk window would have fired within 200 ms and,
        // finding nothing, eventually replaced the status. Prove none ran.
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(loop.checkResult)
        XCTAssertEqual(model.inspector.status,
                       L("The /tap-check run did not finish; review the fix above."))
    }
}

private extension ReviewAgentLoopMachine.Pending {
    func withPhase(_ phase: Phase) -> Self {
        var copy = self
        copy.phase = phase
        return copy
    }
}
#endif
