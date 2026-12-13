#if os(macOS)
import XCTest
@testable import AdbyCore

final class TerminalOutputDecoderTests: XCTestCase {
    private func decode(_ chunks: [String]) -> TerminalOutputDecoder {
        var decoder = TerminalOutputDecoder()
        for chunk in chunks { decoder.append(Data(chunk.utf8)) }
        return decoder
    }

    func testStripsANSIAndOSCSequences() {
        let decoder = decode(["\u{1B}[31mRed\u{1B}[0m \u{1B}]0;title\u{07}text\n"])
        XCTAssertEqual(decoder.text, "Red text")
        XCTAssertFalse(decoder.truncated)
    }

    func testCarriageReturnKeepsOnlyTheLatestProgressLine() {
        let decoder = decode(["10%\r20%\r100%\n"])
        XCTAssertEqual(decoder.text, "100%")
    }

    func testCRLFDoesNotCreateBlankLines() {
        let decoder = decode(["first\r\nsecond\r\n"])
        XCTAssertEqual(decoder.text, "first\nsecond")
    }

    func testBackspaceDeletesThePreviousCharacter() {
        let decoder = decode(["abc\u{08}\u{08}d"])
        XCTAssertEqual(decoder.text, "ad")
    }

    func testSplitUTF8SequenceAcrossReads() {
        let bytes = Array("中文\n".utf8)
        var decoder = TerminalOutputDecoder()
        decoder.append(Data(bytes.prefix(2)))
        XCTAssertEqual(decoder.text, "")
        decoder.append(Data(bytes.dropFirst(2)))
        XCTAssertEqual(decoder.text, "中文")
    }

    func testAuthenticatedURLsAreRedactedBeforeDisplay() {
        let decoder = decode(["remote https://user:secret@example.com/repo done\n"])
        XCTAssertTrue(decoder.text.contains("<remote URL>"))
        XCTAssertFalse(decoder.text.contains("secret"))
    }

    func testOutputLimitKeepsTheTailAndReportsTruncation() {
        var decoder = TerminalOutputDecoder(limit: 4_096)
        for index in 0..<200 {
            decoder.append(Data((String(repeating: "line-\(index)-", count: 8) + "\n").utf8))
        }
        XCTAssertTrue(decoder.truncated)
        XCTAssertLessThanOrEqual(decoder.byteCount, 4_096 + 4_096 / 2)
        XCTAssertTrue(decoder.text.hasSuffix("line-199-" + String(repeating: "line-199-", count: 7)))
        XCTAssertFalse(decoder.text.hasPrefix("line-0-"))
    }

    func testResetClearsPendingStateAndTruncation() {
        var decoder = TerminalOutputDecoder(limit: 4_096)
        decoder.append(Data(String(repeating: "x", count: 5_000).utf8))
        decoder.append(Data("tail\n".utf8))
        XCTAssertTrue(decoder.truncated)
        decoder.reset()
        XCTAssertEqual(decoder.text, "")
        XCTAssertFalse(decoder.truncated)
    }
}

final class HookPromptDetectorTests: XCTestCase {
    func testRecognizesYesNoPrompts() {
        for text in ["Push? (y/N)", "Continue? [Y/n]", "继续推送？(Y/N)", "Proceed (yes/no)",
                     "是否继续推送？ (是/否)"] {
            XCTAssertEqual(HookPromptDetector.detect(text), .yesNo, text)
        }
    }

    func testRecognizesGenericConfirmation() {
        XCTAssertEqual(HookPromptDetector.detect("Review finished.\nContinue?"), .confirmation)
        XCTAssertEqual(HookPromptDetector.detect("检查完成，是否继续推送？"), .confirmation)
    }

    func testRecognizesCredentialAndHostVerificationPrompts() {
        for text in ["Password:", "Enter passphrase for key:",
                     "Are you sure you want to continue connecting (yes/no/[fingerprint])?",
                     "请输入密码：", "验证码："] {
            XCTAssertEqual(HookPromptDetector.detect(text), .credential, text)
        }
    }

    func testNonInteractiveTailIsNotAPrompt() {
        XCTAssertNil(HookPromptDetector.detect("Review finished. Do you want to see y/n details?\nDone."))
        XCTAssertNil(HookPromptDetector.detect("3 files changed\n"))
        XCTAssertNil(HookPromptDetector.detect(""))
    }
}
#endif
