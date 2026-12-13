#if os(macOS)
import Foundation
import AdbyCore

/// The pure state machine for the review → fix → /tap-check → verify loop.
/// Owned by `ReviewAgentLoopCoordinator`, which supplies the ACP session and
/// the device state and performs the effects; every decision here is a pure
/// function of its inputs, so the loop's behavior is unit-testable.
enum ReviewAgentLoopMachine {
    /// A staged "Send & Verify" run: which review prompt to wait for, what to
    /// run when the agent finishes that prompt, and what to verify afterwards.
    struct Pending: Equatable {
        enum Phase: Equatable { case fix, tapCheck }
        /// Suffix of the composed review prompt, used to find its user row in
        /// the transcript. Stored as composed, compared trimmed.
        var marker: String
        var phase: Phase = .fix
        /// The agent's advertised tap-check command name; nil when only the
        /// annotation verification was requested.
        var tapCheckCommand: String?
        var verifyAnnotations: Bool
        var annotationIDs: Set<String>
        /// Outbox folder holding the review.md the run was sent with; the
        /// /tap-check result file is expected there. nil for runs without a
        /// package (Check This Change), which stay transcript-only.
        var outboxFolder: String?
        /// Checkout the run was sent to; only its conversation can advance
        /// the run. nil lets any conversation advance it (legacy staging).
        var checkoutPath: String?
        var createdAt: Date = Date()

        init(marker: String, tapCheckCommand: String?, verifyAnnotations: Bool,
             annotationIDs: Set<String>, outboxFolder: String? = nil,
             checkoutPath: String? = nil, createdAt: Date = Date()) {
            self.marker = marker
            self.tapCheckCommand = tapCheckCommand
            self.verifyAnnotations = verifyAnnotations
            self.annotationIDs = annotationIDs
            self.outboxFolder = outboxFolder
            self.checkoutPath = checkoutPath
            self.createdAt = createdAt
        }
    }

    /// What a settled agent prompt means for the staged loop.
    indirect enum Plan: Equatable {
        /// The loop does not advance: no staged run, or the review prompt has
        /// not appeared in the transcript yet, so the completion belongs to
        /// another conversation and the loop keeps waiting.
        case none
        /// The staged run is older than the 45-minute horizon: drop it
        /// silently, the same way the view-based loop did.
        case expired
        /// The agent did not finish cleanly (cancelled or errored): drop the
        /// staged run and say why in `status`.
        case abort(status: String)
        /// The fix finished: advance to the tap-check phase and send `prompt`.
        /// `fallback` applies when the automated prompt cannot be sent (for
        /// example the agent disconnected), matching the previous behavior of
        /// falling through to the end of the loop.
        case tapCheck(prompt: String, status: String, fallback: Plan)
        /// The loop is over: clear the staged run, show `status`, and verify
        /// the annotations when `verify` is true.
        case ended(status: String, verify: Bool)
        /// End of the loop after the automated /tap-check was interrupted
        /// (cancelled, or the agent errored) even though the fix had finished.
        /// Same effects as `ended`, but no check-result.json can exist for a
        /// run that never completed, so the coordinator must not poll.
        case endedWithoutResult(status: String, verify: Bool)
    }

    /// Prompt sent to the agent's advertised tap-check command after the fix;
    /// agent-facing Chinese by design, so the literal is exempt from the UI
    /// localization check.
    static func tapCheckPrompt(command: String) -> String {
        "/\(command) 验收这次设计走查的修复是否符合预期：重点检查本次改动涉及的页面与场景，说明通过项和仍然失败的项。过程中产生的中间文件（UI dump、截图、对比图）一律放在仓库的 build/adby-tmp/ 目录下，不要在仓库根创建临时目录。" // l10n-ignore: agent-facing prompt, not UI text
    }

    /// Prompt behind the "Check This Change" button: asks the agent to verify
    /// the uncommitted edits of the session checkout. Uses the advertised
    /// tap-check command when available, otherwise a plain verification
    /// request. Returns nil when there is nothing to check.
    static func changeCheckPrompt(command: String?, changedFiles: [String]) -> String? {
        var seen = Set<String>()
        let files = changedFiles.filter { seen.insert($0).inserted }
        guard !files.isEmpty else { return nil }
        let list = files.prefix(30).joined(separator: "、") + (files.count > 30 ? "，以及另外 \(files.count - 30) 个文件" : "") // l10n-ignore: agent-facing prompt, not UI text
        guard let command else {
            return "请验收当前会话工作区的未提交改动（共 \(files.count) 个文件：\(list)）：重新构建安装后逐项验证改动是否达到预期，并运行相关的既有测试；明确说明通过项、仍然失败的项和需要人工确认的项。中间文件（UI dump、截图、对比图）放在仓库的 build/adby-tmp/ 目录下，不要在仓库根创建临时目录。" // l10n-ignore: agent-facing prompt, not UI text
        }
        return "/\(command) 验收当前会话工作区的未提交改动（共 \(files.count) 个文件：\(list)）。请完整执行验收：覆盖改动涉及的每个相关场景，保护并运行相关的既有测试，明确说明通过项、仍然失败的项和需要人工确认的项。中间文件（UI dump、截图、对比图）放在仓库的 build/adby-tmp/ 目录下，不要在仓库根创建临时目录。" // l10n-ignore: agent-facing prompt, not UI text
    }

    /// Decision for one settled prompt. `markerSent` reports whether the staged
    /// review prompt is present in the transcript as a user row; `deviceReady`
    /// gates the automatic capture the same way the view-based loop did.
    static func plan(pending: Pending?, now: Date = Date(),
                     stopReason: String?, errorText: String?,
                     markerSent: Bool, deviceReady: Bool) -> Plan {
        guard let pending else { return .none }
        guard now.timeIntervalSince(pending.createdAt) < 45 * 60 else { return .expired }
        guard stopReason != "cancelled", errorText == nil else {
            guard pending.phase == .tapCheck else {
                return .abort(status: L("The agent did not finish the fix; automatic verification was skipped."))
            }
            return interruptedTapCheckEnd(pending: pending, deviceReady: deviceReady)
        }
        guard markerSent else { return .none }
        if pending.phase == .fix, let command = pending.tapCheckCommand {
            return .tapCheck(
                prompt: tapCheckPrompt(command: command),
                status: L("The agent finished the fix; running /%@ to verify it…", command),
                fallback: finish(pending: pending, deviceReady: deviceReady))
        }
        return finish(pending: pending, deviceReady: deviceReady)
    }

    /// End of the loop: after tap-check ran, or immediately when only the
    /// annotation verification was requested.
    private static func finish(pending: Pending, deviceReady: Bool) -> Plan {
        guard pending.verifyAnnotations else {
            return .ended(status: L("The agent finished the fix. Review the /tap-check result above."),
                          verify: false)
        }
        guard deviceReady else {
            return .ended(status: L("The agent finished the fix; select an online device and run Verify Fixes."),
                          verify: false)
        }
        return .ended(status: L("The agent finished; capturing the current page and verifying annotations…"),
                      verify: true)
    }

    /// The fix completed, but the automated /tap-check itself was cancelled or
    /// errored (for example the agent's internal error mid-run). Throwing the
    /// whole run away would lose a fix that is already on disk, so the
    /// annotations are still verified on device and the status explains that
    /// the command did not finish. A result file cannot exist for this run.
    private static func interruptedTapCheckEnd(pending: Pending, deviceReady: Bool) -> Plan {
        let command = pending.tapCheckCommand ?? "tap-check"
        guard pending.verifyAnnotations else {
            return .endedWithoutResult(
                status: L("The /%@ run did not finish; review the fix above.", command),
                verify: false)
        }
        guard deviceReady else {
            return .endedWithoutResult(
                status: L("The /%@ run did not finish; select an online device and run Verify Fixes.", command),
                verify: false)
        }
        return .endedWithoutResult(
            status: L("The /%@ run did not finish; capturing the current page and verifying annotations instead.", command),
            verify: true)
    }
}
#endif
