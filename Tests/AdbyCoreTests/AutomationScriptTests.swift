import XCTest
@testable import AdbyCore

final class AutomationScriptTests: XCTestCase {
    private func parse(_ json: String) throws -> AutomationScript.Document {
        try AutomationScript.parse(Data(json.utf8))
    }

    private func expectViolation(_ json: String, contains: String) {
        XCTAssertThrowsError(try parse(json)) { error in
            let message = (error as? AutomationScript.Violation)?.message ?? "\(error)"
            XCTAssertTrue(message.contains(contains), "Expected \(contains) in: \(message)")
        }
    }

    func testParsesEveryAction() throws {
        let document = try parse("""
        {
          "schemaVersion": 1,
          "name": "smoke",
          "steps": [
            {"action": "capture", "output": "01-home.png"},
            {"action": "dumpTree", "output": "01-home.json"},
            {"action": "tap", "x": 100, "y": 200},
            {"action": "swipe", "x": 10, "y": 20, "toX": 30, "toY": 40, "durationMs": 300},
            {"action": "type", "text": "hello"},
            {"action": "waitFor", "durationMs": 250},
            {"action": "assertExists", "resourceID": "com.app:id/title", "timeoutMs": 3000},
            {"action": "assertBounds", "resourceID": "com.app:id/title", "minWidth": 10, "maxHeight": 80}
          ]
        }
        """)
        XCTAssertEqual(document.name, "smoke")
        XCTAssertEqual(document.steps.map(\.action), AutomationScript.Step.Action.allCases)
        XCTAssertEqual(document.steps[2].x, 100)
        XCTAssertEqual(document.steps[3].toY, 40)
        XCTAssertEqual(document.steps[7].maxHeight, 80)
    }

    func testRejectsUnknownFieldsInsteadOfIgnoringThem() {
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "waitFor", "durationMs": 10}], "extra": 1}"#,
                        contains: "unknown field extra")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "waitFor", "durationMs": 10, "delay": 5}]}"#,
                        contains: "unknown field delay")
    }

    func testRejectsWrongSchemaAndEmptyDocuments() {
        expectViolation(#"{"schemaVersion": 2, "name": "x", "steps": []}"#, contains: "schemaVersion")
        expectViolation(#"{"name": "x", "steps": []}"#, contains: "schemaVersion")
        expectViolation(#"{"schemaVersion": 1, "name": "  ", "steps": []}"#, contains: "name")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": []}"#, contains: "no steps")
    }

    func testRejectsTooManySteps() {
        let steps = Array(repeating: #"{"action": "waitFor", "durationMs": 1}"#,
                          count: AutomationScript.maximumSteps + 1).joined(separator: ",")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": ["# + steps + "]}", contains: "At most")
    }

    func testCoordinateActionsRequireCompleteCoordinates() {
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "tap", "x": 1}]}"#, contains: "tap needs x and y")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "swipe", "x": 1, "y": 2, "toX": 3}]}"#,
                        contains: "swipe needs")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "tap", "x": 1, "y": 2, "toX": 3}]}"#,
                        contains: "unknown field toX")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "swipe", "x": 1, "y": 2, "toX": 3, "toY": 4, "durationMs": 10}]}"#,
                        contains: "durationMs must be within")
    }

    func testTypeRejectsNonAsciiAndOversizedText() {
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "type", "text": ""}]}"#, contains: "needs text")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "type", "text": "你好"}]}"#,
                        contains: "ASCII")
        let long = String(repeating: "a", count: MirrorProtocol.injectTextMaxLength + 1)
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "type", "text": ""# + long + #""}]}"#,
                        contains: "exceeds")
    }

    func testOutputMustBeAFileNameWithTheRightSuffix() {
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "capture", "output": "../x.png"}]}"#,
                        contains: "never a path")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "capture", "output": "a/b.png"}]}"#,
                        contains: "never a path")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "capture", "output": "x.json"}]}"#,
                        contains: ".png")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "dumpTree", "output": "x.png"}]}"#,
                        contains: ".json")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "tap", "x": 1, "y": 2, "output": "x.png"}]}"#,
                        contains: "unknown field output")
    }

    func testAssertionsRequireATarget() {
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "assertExists"}]}"#,
                        contains: "resourceID or text")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "assertBounds", "resourceID": "id/x"}]}"#,
                        contains: "at least one of")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "assertBounds", "minWidth": 10}]}"#,
                        contains: "needs resourceID")
    }

    func testWaitForNeedsPositiveDuration() {
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "waitFor"}]}"#, contains: "needs durationMs")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "waitFor", "durationMs": 0}]}"#,
                        contains: "positive")
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "waitFor", "durationMs": 60001}]}"#,
                        contains: "within")
    }

    func testRejectsNonObjectAndUnknownAction() {
        XCTAssertThrowsError(try AutomationScript.parse(Data("[]".utf8)))
        expectViolation(#"{"schemaVersion": 1, "name": "x", "steps": [{"action": "shell", "text": "rm -rf /"}]}"#,
                        contains: "unknown action")
    }

    func testExitCodesAreStable() {
        XCTAssertEqual(AutomationScript.ExitCode.passed.rawValue, 0)
        XCTAssertEqual(AutomationScript.ExitCode.assertionFailed.rawValue, 2)
        XCTAssertEqual(AutomationScript.ExitCode.environmentMissing.rawValue, 3)
        XCTAssertEqual(AutomationScript.ExitCode.invalidScript.rawValue, 4)
    }
}
