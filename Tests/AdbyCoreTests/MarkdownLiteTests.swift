import XCTest
@testable import AdbyCore

final class MarkdownLiteTests: XCTestCase {
    private func firstBlock(_ markdown: String) -> MarkdownLite.Block? {
        MarkdownLite.parse(markdown).first
    }

    func testHeadingsAndParagraphs() throws {
        let blocks = MarkdownLite.parse("""
        # Title
        Intro line
        continues here.

        ## Section
        """)
        XCTAssertEqual(blocks.count, 3)
        guard case .heading(let level, let inlines) = blocks[0] else { return XCTFail("heading expected") }
        XCTAssertEqual(level, 1)
        XCTAssertEqual(inlines, [.text("Title")])
        guard case .paragraph(let paragraph) = blocks[1] else { return XCTFail("paragraph expected") }
        XCTAssertEqual(paragraph, [.text("Intro line\ncontinues here.")])
        guard case .heading(let sectionLevel, _) = blocks[2] else { return XCTFail("heading expected") }
        XCTAssertEqual(sectionLevel, 2)
    }

    func testCodeFenceCompleteAndStreaming() throws {
        guard case .code(let language, let text, let complete)? = firstBlock("```kotlin\nfun main() {}\n```") else {
            return XCTFail("code expected")
        }
        XCTAssertEqual(language, "kotlin")
        XCTAssertEqual(text, "fun main() {}")
        XCTAssertTrue(complete)

        guard case .code(nil, let openText, let openComplete)? = firstBlock("```\nval x = 1") else {
            return XCTFail("unclosed code expected")
        }
        XCTAssertEqual(openText, "val x = 1")
        XCTAssertFalse(openComplete)
    }

    func testListsAllowOneIndentLevel() throws {
        let blocks = MarkdownLite.parse("""
        - top
          - nested
        * sibling
        1. first
          2) second
        """)
        XCTAssertEqual(blocks.count, 5)
        guard case .bullet(0, [.text("top")]) = blocks[0] else { return XCTFail("bullet expected") }
        guard case .bullet(1, [.text("nested")]) = blocks[1] else { return XCTFail("nested bullet expected") }
        guard case .bullet(0, [.text("sibling")]) = blocks[2] else { return XCTFail("bullet expected") }
        guard case .numbered(0, 1, [.text("first")]) = blocks[3] else { return XCTFail("numbered expected") }

        guard case .numbered(1, 2, [.text("second")]) = MarkdownLite.parse("  2) second")[0] else {
            return XCTFail("nested numbered expected")
        }
    }

    func testQuotesDividersAndBlankLines() throws {
        let blocks = MarkdownLite.parse("""
        > quoted
        > second

        ---

        after
        """)
        XCTAssertEqual(blocks.count, 3)
        guard case .quote([.text("quoted\nsecond")]) = blocks[0] else { return XCTFail("quote expected") }
        XCTAssertEqual(blocks[1], .divider)
        XCTAssertEqual(blocks[2], .paragraph([.text("after")]))
    }

    func testInlineSpans() throws {
        XCTAssertEqual(
            MarkdownLite.inlines("**bold** and *italic* with `a*b` and ~~old~~"),
            [
                .bold("bold"),
                .text(" and "),
                .italic("italic"),
                .text(" with "),
                .code("a*b"),
                .text(" and "),
                .strikethrough("old")
            ]
        )
    }

    func testLinksAndLiteralMarkers() throws {
        XCTAssertEqual(
            MarkdownLite.inlines("see [docs](https://example.com/a) now"),
            [.text("see "), .link(text: "docs", url: "https://example.com/a"), .text(" now")]
        )
        XCTAssertEqual(MarkdownLite.inlines("file_name stays"), [.text("file_name stays")])
        XCTAssertEqual(MarkdownLite.inlines("**unclosed and *also"), [.text("**unclosed and *also")])
        XCTAssertEqual(MarkdownLite.inlines("a ` b"), [.text("a ` b")])
    }

    func testPipeTextWithoutSeparatorStaysParagraph() throws {
        let blocks = MarkdownLite.parse("| a | b |\nplain")
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0], .paragraph([.text("| a | b |\nplain")]))
    }

    func testSetextHeadings() throws {
        let blocks = MarkdownLite.parse("""
        Title
        =====

        Subtitle
        ---
        """)
        XCTAssertEqual(blocks.count, 2)
        guard case .heading(1, [.text("Title")]) = blocks[0] else { return XCTFail("setext h1 expected") }
        guard case .heading(2, [.text("Subtitle")]) = blocks[1] else { return XCTFail("setext h2 expected") }
    }

    func testTablesWithAlignmentAndEscapedPipes() throws {
        let blocks = MarkdownLite.parse("""
        | Name | Value |
        | :--- | ----: |
        | `a` | 1 |
        | a \\| b | 2 |
        """)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0], .table(
            header: [[.text("Name")], [.text("Value")]],
            rows: [
                [[.code("a")], [.text("1")]],
                [[.text("a | b")], [.text("2")]]
            ],
            alignments: [.leading, .trailing]
        ))
    }

    func testTaskListsAndNestedDepth() throws {
        let blocks = MarkdownLite.parse("""
        - [ ] todo
        - [x] done
            - deep
        """)
        XCTAssertEqual(blocks.count, 3)
        guard case .task(false, 0, [.text("todo")]) = blocks[0] else { return XCTFail("open task expected") }
        guard case .task(true, 0, [.text("done")]) = blocks[1] else { return XCTFail("done task expected") }
        guard case .bullet(2, [.text("deep")]) = blocks[2] else { return XCTFail("nested depth expected") }
    }

    func testNestedSpansImagesAndAutolinks() throws {
        XCTAssertEqual(
            MarkdownLite.inlines("**see `file.kt`**"),
            [.boldInlines([.text("see "), .code("file.kt")])]
        )
        XCTAssertEqual(
            MarkdownLite.inlines("![shot](https://example.com/a.png)"),
            [.image(alt: "shot", url: "https://example.com/a.png")]
        )
        XCTAssertEqual(
            MarkdownLite.inlines("<https://example.com>"),
            [.link(text: "https://example.com", url: "https://example.com")]
        )
        XCTAssertEqual(MarkdownLite.inlines("\\*literal\\*"), [.text("*literal*")])
    }

    func testCRLFAndEmptyInput() throws {
        XCTAssertEqual(MarkdownLite.parse(""), [])
        XCTAssertEqual(MarkdownLite.parse("a\r\nb"), [.paragraph([.text("a\nb")])])
    }

    func testTruncatedStreamingSyntaxStaysLiteral() throws {
        // Streaming chunks can end in the middle of link/image syntax; parsing
        // must never trap on a trailing marker.
        XCTAssertEqual(MarkdownLite.inlines("done!"), [.text("done!")])
        XCTAssertEqual(MarkdownLite.inlines("!"), [.text("!")])
        XCTAssertEqual(MarkdownLite.inlines("see ![shot"), [.text("see ![shot")])
        XCTAssertEqual(MarkdownLite.inlines("![shot]"), [.text("![shot]")])
        XCTAssertEqual(MarkdownLite.inlines("[a]("), [.text("[a](")])
    }

    func testLargeStreamingParseBudget() throws {
        var source = ""
        while source.utf8.count < 50_000 {
            source += "## Heading\n- item with **bold** and `code`\n```swift\nlet x = 1\n```\n\n"
        }
        let start = Date()
        let blocks = MarkdownLite.parse(source)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(blocks.isEmpty)
        XCTAssertLessThan(elapsed, 0.5, "50 KB parse should stay well below a frame budget")
    }
}
