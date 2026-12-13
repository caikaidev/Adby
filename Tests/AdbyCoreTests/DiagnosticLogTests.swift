import XCTest
@testable import AdbyCore

final class DiagnosticLogTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("adby-logtest-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func logFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("adby-") }
    }

    func testWritesTimestampedRecordsWithIndentedContinuationLines() throws {
        let log = DiagnosticLog(directory: dir)
        log.info("device", "列表变化")
        log.error("cmd", "$ adb devices\r\nerror: no devices\n\n")
        log.flush()
        let text = try String(contentsOf: log.currentFileURL, encoding: .utf8)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(lines.count, 4, text)
        XCTAssertTrue(lines[0].hasSuffix(" [INFO] [device] 列表变化"), lines[0])
        XCTAssertNotNil(lines[0].range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3} "#, options: .regularExpression))
        XCTAssertTrue(lines[1].hasSuffix("[ERROR] [cmd] $ adb devices"), lines[1])
        XCTAssertEqual(lines[2], "    error: no devices")
        XCTAssertEqual(lines[3], "")
    }

    func testRotatesBySizeAndPrunesOldFiles() throws {
        let log = DiagnosticLog(directory: dir, maxFileBytes: 1_024, maxLogFiles: 3)
        for i in 0..<200 { log.info("t", "line \(i) " + String(repeating: "x", count: 60)) }
        log.flush()
        let files = try logFiles()
        XCTAssertEqual(files.count, 3, files.map(\.lastPathComponent).description)
        for file in files {
            let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
            XCTAssertLessThanOrEqual(size, 1_024)
        }
        // The newest record survives pruning.
        let current = try String(contentsOf: log.currentFileURL, encoding: .utf8)
        XCTAssertTrue(current.contains("line 199 "))
    }

    func testPruneKeepsMostRecentlyModified() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        for i in 0..<5 {
            let url = dir.appendingPathComponent("adby-\(i).log")
            FileManager.default.createFile(atPath: url.path, contents: Data())
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(Double(i) * 60)], ofItemAtPath: url.path)
        }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("other.txt").path, contents: Data())
        DiagnosticLog.prune(directory: dir, prefix: "adby-", suffix: ".log", keep: 2)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names, ["adby-3.log", "adby-4.log", "other.txt"])
    }

    func testTranscriptRecordsHeaderOutputAndFooter() throws {
        let log = DiagnosticLog(directory: dir)
        let transcript = log.makeTranscript(name: "build install!", header: "# Build")
        transcript.append("> Task :app:assembleDebug\n")
        transcript.append("BUILD SUCCESSFUL\n")
        transcript.close(footer: "# 结束：exit 0")
        transcript.append("ignored after close")
        transcript.flush()
        XCTAssertTrue(transcript.url.lastPathComponent.hasSuffix("-build_install_.log"), transcript.url.lastPathComponent)
        XCTAssertEqual(transcript.url.deletingLastPathComponent().lastPathComponent, "scripts")
        let text = try String(contentsOf: transcript.url, encoding: .utf8)
        XCTAssertEqual(text, "# Build\n> Task :app:assembleDebug\nBUILD SUCCESSFUL\n\n# 结束：exit 0\n")
    }

    func testCommandLineQuotesOnlyWhenNeeded() {
        XCTAssertEqual(DiagnosticLog.commandLine("adb", ["-s", "emulator-5554", "shell", "ps", "-A", "-o", "PID,NAME"]),
                       "adb -s emulator-5554 shell ps -A -o PID,NAME")
        XCTAssertEqual(DiagnosticLog.commandLine("scrcpy", ["--window-title=Pixel 8 · abc", "it's"]),
                       "scrcpy '--window-title=Pixel 8 · abc' 'it'\\''s'")
    }

    func testExcerptKeepsHeadAndTail() {
        let text = String(repeating: "a", count: 500) + String(repeating: "b", count: 500)
        let short = DiagnosticLog.excerpt(text, limit: 100)
        XCTAssertTrue(short.hasPrefix(String(repeating: "a", count: 50) + "\n…"))
        XCTAssertTrue(short.hasSuffix("…\n" + String(repeating: "b", count: 50)))
        XCTAssertEqual(DiagnosticLog.excerpt("  ok \n"), "ok")
    }

    func testConcurrentWritersDoNotInterleaveRecords() throws {
        let log = DiagnosticLog(directory: dir)
        DispatchQueue.concurrentPerform(iterations: 400) { i in log.info("t", "record-\(i)") }
        log.flush()
        let lines = try String(contentsOf: log.currentFileURL, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 400)
        XCTAssertEqual(Set(lines.map { $0.components(separatedBy: "record-").last ?? "" }).count, 400)
        XCTAssertTrue(lines.allSatisfy { $0.contains("[INFO] [t] record-") })
    }
}
