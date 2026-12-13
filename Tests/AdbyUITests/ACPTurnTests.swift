#if os(macOS)
import XCTest
import AdbyAgentKit
import AdbyCore
@testable import Adby

/// Turn derivation, tool summaries, streaming split and huge-output
/// truncation — the pure data layer of the turn workbench.
final class ACPTurnTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Localization.shared.use(.english)
    }

    override func tearDown() {
        Localization.shared.use(.system)
        super.tearDown()
    }

    private func entry(
        _ kind: ACPConnectionModel.EntryKind,
        _ text: String,
        stopReason: String? = nil
    ) -> ACPConnectionModel.Entry {
        var e = ACPConnectionModel.Entry(kind: kind, text: text)
        e.turnStopReason = stopReason
        return e
    }

    private func toolEntry(_ kind: String, status: String) -> ACPConnectionModel.Entry {
        var e = ACPConnectionModel.Entry(kind: .tool, text: "\(kind) · \(status)")
        e.toolKind = kind
        e.toolStatus = status
        return e
    }

    // MARK: - ACPTurnBuilder

    func testTurnsSplitAtUserEntries() {
        let transcript = [
            entry(.system, "notice"),
            entry(.user, "First question"),
            entry(.assistant, "First answer"),
            entry(.user, "Second question"),
            entry(.assistant, "Streaming…"),
        ]
        let turns = ACPTurnBuilder.turns(from: transcript, isPrompting: true)
        XCTAssertEqual(turns.count, 3)
        XCTAssertEqual(turns[0].status, .completed) // leading notices
        XCTAssertEqual(turns[1].title, "First question")
        XCTAssertEqual(turns[1].status, .completed)
        XCTAssertEqual(turns[2].title, "Second question")
        XCTAssertEqual(turns[2].status, .running)
        XCTAssertEqual(turns[2].question, "Second question")
    }

    func testRunningOnlyAffectsLatestTurn() {
        let transcript = [
            entry(.user, "Q1", stopReason: "end_turn"),
            entry(.assistant, "A1"),
            entry(.user, "Q2"),
        ]
        let turns = ACPTurnBuilder.turns(from: transcript, isPrompting: true)
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns[0].status, .completed)
        XCTAssertEqual(turns[1].status, .running)
    }

    func testStatusFromStopReason() {
        XCTAssertEqual(statusFor(stopReason: "cancelled"), .cancelled)
        XCTAssertEqual(statusFor(stopReason: "error"), .failed)
        XCTAssertEqual(statusFor(stopReason: "end_turn"), .completed)
        XCTAssertEqual(statusFor(stopReason: nil), .completed)
    }

    private func statusFor(stopReason: String?) -> ACPTurnStatus {
        let transcript = [
            entry(.user, "Q", stopReason: stopReason),
            entry(.assistant, "A"),
        ]
        let turns = ACPTurnBuilder.turns(from: transcript, isPrompting: false)
        return turns[0].status
    }

    func testAnswerStartsAfterLastTool() {
        let final = entry(.assistant, "final answer")
        let transcript = [
            entry(.user, "Q"),
            entry(.assistant, "intro"),
            toolEntry("read", status: "completed"),
            toolEntry("edit", status: "completed"),
            final,
            entry(.assistant, "more"),
        ]
        let turns = ACPTurnBuilder.turns(from: transcript, isPrompting: false)
        XCTAssertEqual(turns[0].answerEntryID, final.id)
    }

    func testAnswerFallsBackToFirstAssistant() {
        let first = entry(.assistant, "only text")
        let transcript = [entry(.user, "Q"), first]
        let turns = ACPTurnBuilder.turns(from: transcript, isPrompting: false)
        XCTAssertEqual(turns[0].answerEntryID, first.id)
    }

    func testToolOnlyTurnHasNoAnswerAnchor() {
        let transcript = [entry(.user, "Q"), toolEntry("execute", status: "completed")]
        let turns = ACPTurnBuilder.turns(from: transcript, isPrompting: false)
        XCTAssertNil(turns[0].answerEntryID)
    }

    func testTitleTruncatesLongFirstLine() {
        let long = String(repeating: "a", count: 100)
        XCTAssertEqual(ACPTurnBuilder.titleLine(long).count, 61) // 60 + ellipsis
        XCTAssertTrue(ACPTurnBuilder.titleLine(long).hasSuffix("…"))
        XCTAssertEqual(ACPTurnBuilder.titleLine("line one\nline two"), "line one")
        XCTAssertEqual(ACPTurnBuilder.titleLine("  \n  spaced first  "), "spaced first")
    }

    func testEmptyTranscriptYieldsNoTurns() {
        XCTAssertTrue(ACPTurnBuilder.turns(from: [], isPrompting: false).isEmpty)
    }

    func testPreambleTurnCoversNoticesWithoutPrompt() {
        let transcript = [
            entry(.system, "notice 1"),
            entry(.plan, ""),
        ]
        let turns = ACPTurnBuilder.turns(from: transcript, isPrompting: false)
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns[0].title, "Session Start")
        XCTAssertEqual(turns[0].question, "")
    }

    // MARK: - ToolActivitySummary

    func testToolSummaryCountsAndFailures() {
        let transcript = [
            entry(.user, "Q"),
            toolEntry("read", status: "completed"),
            toolEntry("read", status: "completed"),
            toolEntry("edit", status: "completed"),
            toolEntry("execute", status: "failed"),
            toolEntry("bash", status: "in_progress"),
            entry(.assistant, "done"),
        ]
        let turns = ACPTurnBuilder.turns(from: transcript, isPrompting: false)
        let summary = turns[0].toolSummary
        XCTAssertEqual(summary.read, 2)
        XCTAssertEqual(summary.edited, 1)
        XCTAssertEqual(summary.executed, 1)
        XCTAssertEqual(summary.other, 1)
        XCTAssertEqual(summary.failed, 1)
        XCTAssertTrue(summary.hasFailed)
        XCTAssertEqual(summary.total, 5)
        XCTAssertEqual(summary.failedEntryIDs.count, 1)
        XCTAssertTrue(summary.label.contains("2"))
        XCTAssertTrue(summary.label.contains("1 failed"))
    }

    func testToolSummaryLabelWithoutTools() {
        let summary = ToolActivitySummary(entries: [entry(.assistant, "no tools")])
        XCTAssertEqual(summary.total, 0)
        XCTAssertEqual(summary.label, "Tool Activity")
    }

    // MARK: - StreamSplit

    func testSplitAtLastBlankLine() {
        let (stable, tail) = StreamSplit.split("para1\n\npara2\n\npara3")
        XCTAssertEqual(stable, "para1\n\npara2")
        XCTAssertEqual(tail, "para3")
    }

    func testSplitWithoutBlankLineKeepsEverythingInTail() {
        let (stable, tail) = StreamSplit.split("hello world")
        XCTAssertEqual(stable, "")
        XCTAssertEqual(tail, "hello world")
    }

    func testSplitSkipsBlankLinesInsideCodeFence() {
        let text = "a\n\n```\ncode\n\nstill code\n```\n\nafter"
        let (stable, tail) = StreamSplit.split(text)
        XCTAssertEqual(stable, "a\n\n```\ncode\n\nstill code\n```")
        XCTAssertEqual(tail, "after")
    }

    func testOpenFenceKeepsStreamingBlockInTail() {
        let (stable, tail) = StreamSplit.split("a\n\n```swift\nlet x = 1")
        XCTAssertEqual(stable, "a")
        XCTAssertEqual(tail, "```swift\nlet x = 1")
    }

    func testTrailingBlankLineLeavesEmptyTail() {
        let (stable, tail) = StreamSplit.split("a\n\nb\n\n")
        XCTAssertFalse(stable.isEmpty)
        XCTAssertTrue(tail.isEmpty)
    }

    func testSplitRendersExactlyLikeWholeParse() {
        let samples = [
            "# Heading\n\n- one\n- two\n\nplain paragraph text\n\n> quoted\n\nafter",
            "intro\n\n```swift\nfunc a() {}\n```\n\noutro",
            "Title\n===\n\ncontent\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\nend",
        ]
        for text in samples {
            let (stable, tail) = StreamSplit.split(text)
            XCTAssertEqual(
                MarkdownLite.parse(stable) + MarkdownLite.parse(tail),
                MarkdownLite.parse(text),
                "split render differs for: \(text)"
            )
        }
    }

    // MARK: - Huge output truncation

    @MainActor
    func testTextDetailBelowLimitIsUntouched() {
        let detail = ACPConnectionModel.textDetail("short output", callID: "call-1")
        XCTAssertEqual(detail.text, "short output")
        XCTAssertEqual(detail.omittedBytes, 0)
        XCTAssertNil(detail.tailText)
        XCTAssertNil(detail.fullLogURL)
    }

    @MainActor
    func testTextDetailTruncatesHugeOutput() throws {
        let huge = String(repeating: "x", count: 100_000)
        let detail = ACPConnectionModel.textDetail(huge, callID: "call-\(UUID().uuidString)")
        XCTAssertEqual(detail.omittedBytes, 100_000 - 2 * ACPConnectionModel.toolDetailKeepBytes)
        XCTAssertEqual(detail.text?.utf8.count, ACPConnectionModel.toolDetailKeepBytes)
        XCTAssertEqual(detail.tailText?.utf8.count, ACPConnectionModel.toolDetailKeepBytes)
        let url = try XCTUnwrap(detail.fullLogURL)
        let written = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(written, huge)
    }

    func testToolOutputStoreSanitizesIdentifiers() throws {
        let url = ToolOutputStore.persist("log content", id: "../evil name/🔥")
        XCTAssertFalse(url.lastPathComponent.contains(" "))
        XCTAssertFalse(url.lastPathComponent.contains("/"))
        XCTAssertFalse(url.lastPathComponent.contains(".."))
        let written = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(written, "log content")
    }
}
#endif
