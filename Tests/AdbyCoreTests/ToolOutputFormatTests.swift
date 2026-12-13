#if os(macOS)
import XCTest
@testable import AdbyCore

final class ToolOutputFormatTests: XCTestCase {
    func testPrettyPrintsJSONObjectsForReading() {
        let raw = "{\"exitCode\":0,\"zip\":\"/tmp/a.zip\"}"
        let display = ToolOutputFormat.display(raw)
        XCTAssertTrue(display.contains("\n"), "pretty printing adds newlines")
        XCTAssertTrue(display.contains("\"exitCode\" : 0"))
        XCTAssertFalse(display.contains("\\\""), "escapes are gone")
    }

    func testUnescapesJSONStringLiterals() {
        let literal = #""{\"exitCode\":0}""#
        let display = ToolOutputFormat.display(literal)
        XCTAssertEqual(display, "{\n  \"exitCode\" : 0\n}")
    }

    func testLeavesPlainOutputAlone() {
        let output = "ok 12 tests in 0.3s\n"
        XCTAssertEqual(ToolOutputFormat.display(output), output)
        XCTAssertEqual(ToolOutputFormat.display(""), "")
    }
}
#endif
