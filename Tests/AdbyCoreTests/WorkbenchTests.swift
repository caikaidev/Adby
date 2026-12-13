import Foundation
import XCTest
@testable import AdbyCore

final class WorkbenchTests: XCTestCase {
    func testSplitAndCollapse() {
        let shell = WorkspaceLeaf.shell(UUID())
        var state = WorkspaceArrangement(shell)
        state.show(.agent, splitStacked: false)
        state.show(.history, splitStacked: true)
        XCTAssertEqual(state.tree, .split(stacked: false, .leaf(shell),
            .split(stacked: true, .leaf(.agent), .leaf(.history))))
        state.zoomed = true
        state.show(shell, splitStacked: true)
        XCTAssertFalse(state.zoomed)
        XCTAssertEqual(state.tree.leaves, [shell, .agent, .history])
        state.hide(shell, fallback: .empty)
        XCTAssertEqual(state.focus, .agent)
        state.hide(.history, fallback: .empty)
        state.hide(.agent, fallback: shell)
        XCTAssertEqual(state.tree, .leaf(shell))
    }

    func testEmptyWorkspaceAndSlug() {
        var state = WorkspaceArrangement(.empty)
        state.show(.source, splitStacked: false)
        XCTAssertEqual(state.tree, .leaf(.source))
        state.show(.verification)
        XCTAssertEqual(state.tree, .leaf(.verification))
        XCTAssertEqual(WorkspaceNaming.slug("  Fix   Login // .UI  "), "fix-login-ui")
        XCTAssertEqual(WorkspaceNaming.slug("../@{.."), "")
    }

    func testMalformedOutputAndOptionsRejected() throws {
        XCTAssertThrowsError(try GitHistory.commits("bad\0row"))
        XCTAssertThrowsError(try GitHistory.files("R100\0old\0"))
        let id = String(repeating: "a", count: 40)
        let commit = try XCTUnwrap(GitHistory.commits("\(id)\0\(id) \(id)\0Ada\0123\0merge\0").first)
        XCTAssertEqual(commit.parents.count, 2)
        XCTAssertThrowsError(try GitHistory.diffArguments(commit: commit, base: "--all", file: nil))
        XCTAssertThrowsError(try GitHistory.diffArguments(commit: commit, base: nil, file: nil))
    }

    func testHistoryAgainstRealRepository() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func git(_ args: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["--literal-pathspecs", "-C", root.path, "-c", "user.name=Test",
                                 "-c", "user.email=test@example.org", "-c", "commit.gpgsign=false"] + args
            process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            return String(decoding: bytes, as: UTF8.self)
        }
        _ = try git(["init", "-q"])
        let file = "a b.kt"
        try "package app".write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        _ = try git(["add", "."])
        _ = try git(["commit", "-qm", "first"])
        let renamed = ":(glob)file\n2.kt"
        _ = try git(["mv", "--", file, renamed])
        _ = try git(["commit", "-qm", "second"])
        let log = try GitHistory.commits(git(GitHistory.logArguments(limit: 10, all: true)))
        XCTAssertEqual(log.map(\.subject), ["second", "first"])
        let first = try XCTUnwrap(log.last)
        let second = try XCTUnwrap(log.first)
        let paths = try GitHistory.files(git(GitHistory.diffArguments(commit: first, base: nil, file: nil)))
        XCTAssertEqual(paths.first?.path, file)
        let changed = try GitHistory.files(git(GitHistory.diffArguments(commit: second, base: first.id, file: nil)))
        let entry = try XCTUnwrap(changed.first)
        XCTAssertEqual(entry.previous, file)
        XCTAssertEqual(entry.path, renamed)
        let patch = try git(GitHistory.diffArguments(commit: second, base: first.id, file: entry))
        XCTAssertTrue(patch.contains("rename from"))
        XCTAssertEqual(try git(["status", "--porcelain"]), "")
    }
}
