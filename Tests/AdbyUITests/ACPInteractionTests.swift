#if os(macOS)
import XCTest
import AdbyAgentKit
@testable import Adby

final class ACPTranscriptFollowTests: XCTestCase {
    func testScrollingUpPausesFollow() {
        XCTAssertEqual(TranscriptScrollFollow.decision(
            previousY: 500, y: 320, atBottom: false, isSuppressed: false
        ), false)
    }

    func testScrollingUpWhileStreamingSuppressionIsWarmStillPauses() {
        XCTAssertEqual(TranscriptScrollFollow.decision(
            previousY: 500, y: 320, atBottom: false, isSuppressed: true
        ), false)
    }

    func testReturningToBottomResumesFollow() {
        XCTAssertEqual(TranscriptScrollFollow.decision(
            previousY: 320, y: 500, atBottom: true, isSuppressed: false
        ), true)
    }

    func testProgrammaticScrollDownIsIgnoredWhileSuppressed() {
        XCTAssertNil(TranscriptScrollFollow.decision(
            previousY: 320, y: 500, atBottom: true, isSuppressed: true
        ))
    }

    func testScrollingDownWithoutReachingBottomKeepsPaused() {
        XCTAssertEqual(TranscriptScrollFollow.decision(
            previousY: 240, y: 320, atBottom: false, isSuppressed: false
        ), false)
    }

    func testTinyLayoutJitterKeepsCurrentMode() {
        XCTAssertNil(TranscriptScrollFollow.decision(
            previousY: 500, y: 500.2, atBottom: true, isSuppressed: false
        ))
    }

    func testProgrammaticScrollSuppressionWindow() {
        let controller = TranscriptScrollController()
        XCTAssertFalse(controller.isSuppressed)
        controller.suppressProgrammaticScroll()
        XCTAssertTrue(controller.isSuppressed)
    }
}

@MainActor
final class ACPErrorPresentationTests: XCTestCase {
    func testInternalErrorExplainsOperationAndKeepsRawDetail() {
        let error = ACPRPCError(code: -32603, message: "Internal error")
        let presentation = ACPConnectionModel.presentation(for: error, operation: .sendingPrompt)
        XCTAssertNotEqual(presentation.message, "Internal error")
        XCTAssertTrue(presentation.message.contains(ACPConnectionModel.AgentOperation.sendingPrompt.label))
        XCTAssertEqual(presentation.detail, "[-32603] Internal error")
    }

    func testAuthErrorMapsToSignInHint() {
        let error = ACPRPCError(code: -32000, message: "Authentication required")
        let presentation = ACPConnectionModel.presentation(for: error, operation: .connecting)
        XCTAssertNotEqual(presentation.message, "Authentication required")
        XCTAssertEqual(presentation.detail, "[-32000] Authentication required")
    }

    func testRejectedRequestIncludesContextAndAgentMessage() {
        let error = ACPRPCError(code: -32602, message: "Invalid params")
        let presentation = ACPConnectionModel.presentation(for: error, operation: .switchingModel)
        XCTAssertTrue(presentation.message.contains(ACPConnectionModel.AgentOperation.switchingModel.label))
        XCTAssertTrue(presentation.message.contains("Invalid params"))
    }

    func testDetailIncludesJSONData() {
        let error = ACPRPCError(
            code: -32603,
            message: "Internal error",
            data: .object(["sessionId": .string("s-1")])
        )
        let detail = ACPConnectionModel.detailText(for: error)
        XCTAssertTrue(detail.contains("[-32603] Internal error"))
        XCTAssertTrue(detail.contains("\"sessionId\":\"s-1\""))
    }
}

@MainActor
final class ACPUsageFormattingTests: XCTestCase {
    func testUsageIncludesTokensAndCost() {
        let usage = ACPUsage(json: .object([
            "used": .number(1200),
            "size": .number(200_000),
            "cost": .object(["amount": .number(0.42), "currency": .string("USD")])
        ]))
        let text = ACPConnectionModel.formatUsage(usage)
        XCTAssertTrue(text.contains("1200 / 200000"))
        XCTAssertTrue(text.contains("0.42 USD"))
    }

    func testUsageWithoutCostStaysTokensOnly() {
        let usage = ACPUsage(json: .object([
            "used": .number(10),
            "size": .number(100)
        ]))
        XCTAssertEqual(ACPConnectionModel.formatUsage(usage), "10 / 100 tokens")
    }
}

@MainActor
final class ACPPermissionRuleTests: XCTestCase {
    private func store() -> (ACPPermissionRuleStore, UserDefaults, String) {
        let name = "adby-acp-rules-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (ACPPermissionRuleStore(defaults: defaults), defaults, name)
    }

    func testMatchesSameProjectAgentAndTitle() {
        let (store, defaults, name) = store()
        defer { defaults.removePersistentDomain(forName: name) }
        store.add(ACPPermissionRule(project: "/repo", agent: "example-agent",
                                    title: "bash", kind: "execute"))
        XCTAssertNotNil(store.match(project: "/repo", agent: "example-agent", title: "bash", kind: "execute"))
        XCTAssertNil(store.match(project: "/repo", agent: "example-agent", title: "edit", kind: "edit"))
        XCTAssertNil(store.match(project: "/other", agent: "example-agent", title: "bash", kind: "execute"))
        XCTAssertNil(store.match(project: "/repo", agent: "other", title: "bash", kind: "execute"))
    }

    func testKindOnlyRuleMatchesAnyTitle() {
        let (store, defaults, name) = store()
        defer { defaults.removePersistentDomain(forName: name) }
        store.add(ACPPermissionRule(project: "/repo", agent: "a", title: "", kind: "read"))
        XCTAssertNotNil(store.match(project: "/repo", agent: "a", title: "Read file", kind: "read"))
    }

    func testAddReplacesDuplicateAndClearScopesByProject() {
        let (store, defaults, name) = store()
        defer { defaults.removePersistentDomain(forName: name) }
        store.add(ACPPermissionRule(project: "/repo", agent: "a", title: "bash", kind: "execute"))
        store.add(ACPPermissionRule(project: "/repo", agent: "a", title: "bash", kind: "execute"))
        store.add(ACPPermissionRule(project: "/other", agent: "a", title: "bash", kind: "execute"))
        XCTAssertEqual(store.rules.count, 2)
        store.removeAll(project: "/repo")
        XCTAssertEqual(store.rules.map(\.project), ["/other"])
    }
}

@MainActor
final class ACPPermissionFlowTests: XCTestCase {
    private func request() -> ACPPermissionRequest {
        try! ACPPermissionRequest(json: .object([
            "sessionId": .string("ses_1"),
            "toolCall": .object([
                "toolCallId": .string("call_1"),
                "title": .string("bash"),
                "kind": .string("execute"),
                "status": .string("pending"),
                "rawInput": .object(["command": .string("swift build")])
            ]),
            "options": .array([
                .object(["optionId": .string("once"), "name": .string("Allow once"),
                         "kind": .string("allow_once")]),
                .object(["optionId": .string("always"), "name": .string("Always allow"),
                         "kind": .string("allow_always")]),
                .object(["optionId": .string("reject"), "name": .string("Reject"),
                         "kind": .string("reject_once")])
            ])
        ]))
    }

    func testInlineCardResolvesSelectedOption() async throws {
        let name = "adby-acp-flow-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let model = ACPConnectionModel(defaults: defaults)

        let task = Task { await model.decidePermission(request()) }
        while model.permissionPrompts.isEmpty { await Task.yield() }
        let prompt = try XCTUnwrap(model.permissionPrompts.first)
        XCTAssertEqual(prompt.title, "bash")
        XCTAssertEqual(prompt.command, "swift build")
        model.resolvePermission(prompt, optionId: "once", remember: false)

        let decision = await task.value
        XCTAssertEqual(decision, .selected("once"))
        XCTAssertTrue(model.permissionPrompts.isEmpty)
    }

    func testAlwaysAllowSkipsTheNextCard() async {
        let name = "adby-acp-flow-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let model = ACPConnectionModel(defaults: defaults)

        let first = Task { await model.decidePermission(request()) }
        while model.permissionPrompts.isEmpty { await Task.yield() }
        model.resolvePermission(model.permissionPrompts[0], optionId: "always", remember: true)
        _ = await first.value
        XCTAssertEqual(model.permissionRuleCount, 1)

        let second = await model.decidePermission(request())
        XCTAssertEqual(second, .selected("always"))
        XCTAssertTrue(model.permissionPrompts.isEmpty)
    }

    func testDisconnectRejectsWaitingCard() async {
        let name = "adby-acp-flow-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let model = ACPConnectionModel(defaults: defaults)

        let task = Task { await model.decidePermission(request()) }
        while model.permissionPrompts.isEmpty { await Task.yield() }
        model.disconnect()

        let decision = await task.value
        XCTAssertEqual(decision, .selected("reject"))
        XCTAssertTrue(model.permissionPrompts.isEmpty)
    }
}

@MainActor
final class ACPCancelWatchdogTests: XCTestCase {
    func testWatchdogFiresAfterTimeout() async {
        let watchdog = CancelWatchdog()
        var fired = false
        watchdog.schedule(nanoseconds: 20_000_000) { fired = true }
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(fired)
    }

    func testCancelledWatchdogDoesNotFire() async {
        let watchdog = CancelWatchdog()
        var fired = false
        watchdog.schedule(nanoseconds: 20_000_000) { fired = true }
        watchdog.cancel()
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(fired)
    }
}

/// Mid-turn echoes of the running prompt must not duplicate the user row.
@MainActor
final class ACPUserEchoTests: XCTestCase {
    private func model() -> (acp: ACPConnectionModel, defaults: UserDefaults, suite: String) {
        let suite = "ACPUserEchoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let acp = ACPConnectionModel(defaults: defaults)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (acp, defaults, suite)
    }

    func testMidTurnEchoOfActivePromptIsDropped() {
        let (acp, _, _) = model()
        let prompt = "单个 icon 的宽度固定在 62dp"
        acp.appendUserFromAgent(prompt)
        acp.appendAssistantFromAgent("FIXED — rebuilt the row measurement.")
        // The agent re-emits the running prompt's user message mid-turn
        // (observed after its internal error); the row is already shown.
        acp.simulateActivePrompt(userText: prompt)
        acp.appendUserFromAgent(prompt)
        XCTAssertEqual(acp.transcript.filter { $0.kind == .user && $0.text == prompt }.count, 1)
    }

    func testEchoAfterPromptSettlesIsKept() {
        let (acp, _, _) = model()
        let prompt = "同一个文案再发一次"
        acp.appendUserFromAgent(prompt)
        acp.appendAssistantFromAgent("第一次回复。")
        acp.simulateActivePrompt(userText: nil) // finishPrompt cleared the state
        acp.appendUserFromAgent(prompt)
        XCTAssertEqual(acp.transcript.filter { $0.kind == .user && $0.text == prompt }.count, 2,
                       "without an active prompt a repeated user row is legitimate content")
    }

    func testDifferentMidTurnUserMessageIsKept() {
        let (acp, _, _) = model()
        acp.simulateActivePrompt(userText: "/tap-check 验收这次修改")
        acp.appendUserFromAgent("回答权限请求的另一条消息")
        XCTAssertTrue(acp.transcript.contains { $0.kind == .user && $0.text == "回答权限请求的另一条消息" })
    }
}

final class SlashPaletteFilterTests: XCTestCase {
    private let client = [
        SlashCommand(id: "/new", summary: "Start a new session"),
        SlashCommand(id: "/fork", summary: "Fork this session"),
        SlashCommand(id: "/exit", summary: "Disconnect and close")
    ]
    private let advertised = [
        SlashCommand(id: "/tap-check", summary: "Accept a change"),
        SlashCommand(id: "/tap-fix", summary: "Fix a bug")
    ]

    func testTypedCommandOnlyMatchesItself() {
        let ids = SlashPaletteFilter.matches(text: "/exit", client: client, advertised: advertised).map(\.id)
        XCTAssertEqual(ids, ["/exit"])
    }

    func testBareSlashShowsClientCommandsOnly() {
        let ids = SlashPaletteFilter.matches(text: "/", client: client, advertised: advertised).map(\.id)
        XCTAssertEqual(ids, ["/new", "/fork", "/exit"])
    }

    func testPrefixFilterIncludesAdvertisedCommandsAfterClientOnes() {
        let ids = SlashPaletteFilter.matches(text: "/ta", client: client, advertised: advertised).map(\.id)
        XCTAssertEqual(ids, ["/tap-check", "/tap-fix"])
    }

    func testFilterIsCaseInsensitive() {
        let ids = SlashPaletteFilter.matches(text: "/E", client: client, advertised: advertised).map(\.id)
        XCTAssertEqual(ids, ["/exit"])
    }

    func testMatchListIsCapped() {
        let ids = SlashPaletteFilter.matches(text: "/t", client: client, advertised: advertised, limit: 1).map(\.id)
        XCTAssertEqual(ids, ["/tap-check"])
    }

    func testPlainTextAndArgumentsHideThePalette() {
        XCTAssertTrue(SlashPaletteFilter.matches(text: "", client: client, advertised: advertised).isEmpty)
        XCTAssertTrue(SlashPaletteFilter.matches(text: "plain text", client: client, advertised: advertised).isEmpty)
        XCTAssertTrue(SlashPaletteFilter.matches(text: "/exit now", client: client, advertised: advertised).isEmpty)
    }
}
#endif
