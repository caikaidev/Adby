#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

final class SourcePreviewTests: XCTestCase {
    func testHighlightPrototypeAndUTF16Jump() throws {
        for (ext, text) in [("xml", "<TextView android:text=\"你好\"/>"), ("kt", "val title = \"😀\""), ("java", "public class Main {}")] {
            let tokens = try SourceHighlight.tokens(text, extension: ext, cancellation: CommandCancellation())
            XCTAssertFalse(tokens.isEmpty)
            XCTAssertTrue(tokens.allSatisfy { NSMaxRange($0.range) <= text.utf16.count })
        }
        XCTAssertTrue(try SourceHighlight.tokens("class plain", extension: "txt", cancellation: CommandCancellation()).isEmpty)
        let text = "😀 first\n你好 second\nthird"
        XCTAssertEqual((text as NSString).substring(with: SourceHighlight.lineRange(text, line: 2)), "你好 second\n")
        XCTAssertEqual(SourceHighlight.lineRange(text, line: 99).location, text.utf16.count)
        let token = CommandCancellation(); token.cancel()
        XCTAssertThrowsError(try SourceHighlight.tokens("val x = 1", extension: "kt", cancellation: token))
    }

    func testQueryHighlightRangesAreLiteralCaseInsensitiveAndBounded() {
        let text = "Example example EXAMPLE 示例 [x] 示例"
        XCTAssertEqual(SourceHighlight.queryRanges(text, query: "example").map {
            (text as NSString).substring(with: $0)
        }, ["Example", "example", "EXAMPLE"])
        XCTAssertEqual(SourceHighlight.queryRanges(text, query: "[x]").count, 1)
        XCTAssertEqual(SourceHighlight.queryRanges(text, query: "示例").count, 2)
        XCTAssertTrue(SourceHighlight.queryRanges(text, query: "   ").isEmpty)
        XCTAssertTrue(SourceHighlight.queryRanges(text, query: "missing").isEmpty)
        XCTAssertEqual(SourceHighlight.queryRanges(String(repeating: "a", count: 500), query: "a", limit: 10).count, 10)
        XCTAssertTrue(SourceHighlight.queryRanges(String(repeating: "a", count: SourceHighlight.maximumBytes + 1),
                                                  query: "a").isEmpty)
    }
}
#endif
