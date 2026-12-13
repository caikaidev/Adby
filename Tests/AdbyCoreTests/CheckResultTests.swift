#if os(macOS)
import XCTest
@testable import AdbyCore

final class CheckResultTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    func testParseCompleteResultWithGateArray() throws {
        let result = try XCTUnwrap(AgentCheckResult.parse(data: json(
            """
            {"schemaVersion":1,"verdict":"fixed",
             "gates":[{"name":"target","state":"passed"},
                      {"name":"existing_tests","state":"passed"},
                      {"name":"regression","state":"failed"}],
             "redReproduction":true,"feedbackZip":"feedback.zip",
             "evidence":"journal.md","summary":"one gate failed",
             "timestamp":"2026-12-03T10:15:00Z"}
            """)))
        XCTAssertEqual(result.verdict, "fixed")
        XCTAssertEqual(result.gates, [
            AgentCheckResult.Gate(name: "target", state: .passed),
            AgentCheckResult.Gate(name: "existing_tests", state: .passed),
            AgentCheckResult.Gate(name: "regression", state: .failed)
        ])
        XCTAssertEqual(result.redReproduced, true)
        XCTAssertEqual(result.feedbackZip, "feedback.zip")
        XCTAssertEqual(result.evidence, "journal.md")
        XCTAssertEqual(result.summary, "one gate failed")
        XCTAssertEqual(result.timestamp, "2026-12-03T10:15:00Z")
        XCTAssertFalse(result.fromTranscript)
    }

    func testParseAcceptsGateMapForm() throws {
        let result = try XCTUnwrap(AgentCheckResult.parse(data: json(
            #"{"schemaVersion":1,"verdict":"not_fixed","gates":{"target":"failed","regression":"passed"}}"#)))
        XCTAssertEqual(result.gates, [
            AgentCheckResult.Gate(name: "regression", state: .passed),
            AgentCheckResult.Gate(name: "target", state: .failed)
        ])
        XCTAssertNil(result.redReproduced)
        XCTAssertNil(result.feedbackZip)
        XCTAssertNil(result.summary)
    }

    func testParseDropsGatesWithUnknownState() throws {
        let result = try XCTUnwrap(AgentCheckResult.parse(data: json(
            #"{"schemaVersion":1,"verdict":"blocked","gates":[{"name":"target","state":"pending"},{"name":"regression","state":"skipped"}]}"#)))
        XCTAssertEqual(result.gates, [AgentCheckResult.Gate(name: "regression", state: .skipped)])
    }

    func testParseRejectsMalformedJSON() {
        XCTAssertNil(AgentCheckResult.parse(data: json("{not json")))
    }

    func testParseRejectsForeignSchemaVersion() {
        XCTAssertNil(AgentCheckResult.parse(data: json(
            #"{"schemaVersion":2,"verdict":"fixed"}"#)))
    }

    func testParseRejectsMissingVerdict() {
        XCTAssertNil(AgentCheckResult.parse(data: json(
            #"{"schemaVersion":1,"gates":[]}"#)))
        XCTAssertNil(AgentCheckResult.parse(data: json(
            #"{"schemaVersion":1,"verdict":""}"#)))
    }

    // MARK: - Transcript fallback

    func testTranscriptFallbackNormalizesSkillStates() throws {
        let result = try XCTUnwrap(AgentCheckResult.fromTranscriptTail([
            "earlier musings about the build",
            "Verification finished.\nVERDICT: NOT_REPRODUCED — the crash never happens on this build."
        ]))
        XCTAssertEqual(result.verdict, "not_reproduced")
        XCTAssertTrue(result.fromTranscript)
        XCTAssertEqual(result.summary,
                       "VERDICT: NOT_REPRODUCED — the crash never happens on this build.")
    }

    func testTranscriptFallbackPrefersNewestRowAndKeepsNotFixedWhole() throws {
        let result = try XCTUnwrap(AgentCheckResult.fromTranscriptTail([
            "The issue is not fixed yet.",
            "Re-checked everything: the target gate now passes. Status: partially-fixed."
        ]))
        XCTAssertEqual(result.verdict, "partially_fixed")
    }

    func testTranscriptFallbackDistinguishesNotFixedFromFixed() throws {
        let result = try XCTUnwrap(AgentCheckResult.fromTranscriptTail(["The spacing is not fixed."]))
        XCTAssertEqual(result.verdict, "not_fixed")
    }

    /// The v3.9 tap-check terminals also finish with passed / failed /
    /// inconclusive; the fallback must recognize them.
    func testTranscriptFallbackRecognizesTapCheckTerminalTokens() throws {
        XCTAssertEqual(AgentCheckResult.fromTranscriptTail(
            ["Verification complete.\nVERDICT: PASSED — every gate has evidence."])?.verdict, "passed")
        XCTAssertEqual(AgentCheckResult.fromTranscriptTail(
            ["VERDICT: FAILED — the regression gate is still red."])?.verdict, "failed")
        XCTAssertEqual(AgentCheckResult.fromTranscriptTail(
            ["VERDICT: INCONCLUSIVE — the tree dump was unreadable."])?.verdict, "inconclusive")
    }

    /// A verdict word in an older reply must not beat the final token in the
    /// newest one, and mid-prose gate failures ("the target gate failed")
    /// must not override the terminal verdict that ends the last reply.
    func testTranscriptFallbackPrefersNewestTerminalOverProseFailures() throws {
        let result = try XCTUnwrap(AgentCheckResult.fromTranscriptTail([
            "The target gate failed on the first attempt.",
            "Re-ran after the rebuild. VERDICT: PASSED"
        ]))
        XCTAssertEqual(result.verdict, "passed")
    }

    func testTranscriptFallbackWithoutVerdictWordIsNil() {
        XCTAssertNil(AgentCheckResult.fromTranscriptTail(["The build finished successfully."]))
        XCTAssertNil(AgentCheckResult.fromTranscriptTail([]))
    }
}
#endif
