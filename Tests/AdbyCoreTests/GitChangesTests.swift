#if os(macOS)
import XCTest
@testable import AdbyCore

final class GitChangesTests: XCTestCase {
    private let token = CommandCancellation()
    private func repository() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-git-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try git(root, ["init", "-q", "-b", "main"])
        return root
    }
    @discardableResult
    private func git(_ root: URL, _ args: [String]) throws -> Data {
        let result = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                       environment: ProcessInfo.processInfo.environment, timeout: 10)
        guard result.0 == 0 else {
            XCTFail("Fixture Git command failed: \(args.first ?? "")")
            throw GitChanges.Failure(message: "Fixture command failed (check configured Git identity for commits).")
        }
        return result.1
    }
    private func write(_ root: URL, _ name: String, _ text: String) throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    private func commit(_ root: URL) throws {
        try git(root, ["add", "."])
        try git(root, ["commit", "-q", "-m", "Add synthetic test fixture\n\nCo-authored-by: Example Bot <bot@example.com>"])
    }

    func testStagedUnstagedAndUntrackedAreSeparateAndReadOnly() throws {
        let root = try repository()
        try write(root, "Example.kt", "val answer = 1\n")
        try commit(root)
        try write(root, "Example.kt", "val answer = 2\n")
        try git(root, ["add", "Example.kt"])
        try write(root, "Example.kt", "val answer = 3\n")
        try write(root, "new file.kt", "new\n")
        try write(root, ".gitignore", "ignored.kt\n")
        try write(root, "ignored.kt", "ignored\n")
        let index = root.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)
        let snapshot = try GitChanges.scan(roots: [root.path, root.path], cancellation: token)
        XCTAssertEqual(snapshot.repositories.count, 1)
        XCTAssertEqual(snapshot.entries.filter { $0.path == "Example.kt" }.count, 2)
        XCTAssertFalse(snapshot.entries.contains { $0.path == "ignored.kt" })
        for area in [GitChanges.Area.staged, .unstaged] {
            let entry = try XCTUnwrap(snapshot.entries.first { $0.path == "Example.kt" && $0.area == area })
            let row = try XCTUnwrap(GitChanges.preview(entry, cancellation: token).rows.first { $0.changed })
            XCTAssertEqual(row.oldText, area == .staged ? "val answer = 1" : "val answer = 2")
            XCTAssertEqual(row.newText, area == .staged ? "val answer = 2" : "val answer = 3")
        }
        let untracked = try XCTUnwrap(snapshot.entries.first { $0.path == "new file.kt" })
        XCTAssertEqual(try GitChanges.preview(untracked, cancellation: token).rows.first?.newLine, 1)
        XCTAssertEqual(before, try Data(contentsOf: index))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path + "/.git/index.lock"))
    }

    func testUnbornRepositorySpecialPathsAndLiteralPathspecs() throws {
        let root = try repository()
        let names = [":(glob)*.kt", "-file.kt", "中文\nfile.kt", "space file.kt"]
        for name in names { try write(root, name, "before\n") }
        try git(root, ["add", "."])
        for name in names { try write(root, name, "after \(name.replacingOccurrences(of: "\n", with: " "))\n") }
        let snapshot = try GitChanges.scan(roots: [root.path], cancellation: token)
        XCTAssertEqual(snapshot.entries.count, 8)
        for entry in snapshot.entries {
            let preview = try GitChanges.preview(entry, cancellation: token)
            XCTAssertEqual(preview.rows.filter(\.changed).count, 1, entry.path)
            XCTAssertEqual(preview.rows.first { $0.changed }?.newLine, 1)
        }
    }

    func testDeletionRenameBinaryModeAndEmptyFiles() throws {
        let root = try repository()
        try write(root, "old.kt", "old\n")
        try write(root, "delete.kt", "delete\n")
        try write(root, "mode.sh", "echo example\n")
        try Data([0, 1, 2]).write(to: root.appendingPathComponent("binary"))
        try commit(root)
        try git(root, ["mv", "old.kt", "renamed.kt"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("delete.kt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path + "/mode.sh")
        try Data([0, 3, 2]).write(to: root.appendingPathComponent("binary"))
        try write(root, "empty", "")
        let snapshot = try GitChanges.scan(roots: [root.path], cancellation: token)
        XCTAssertTrue(snapshot.entries.contains { $0.path == "old.kt" && $0.status == "D" })
        XCTAssertTrue(snapshot.entries.contains { $0.path == "renamed.kt" && $0.status == "A" })
        for name in ["binary", "mode.sh", "empty"] {
            let entry = try XCTUnwrap(snapshot.entries.first { $0.path == name })
            XCTAssertFalse(try GitChanges.preview(entry, cancellation: token).notice.isEmpty)
        }
        let deleted = try XCTUnwrap(snapshot.entries.first { $0.path == "delete.kt" })
        let row = try XCTUnwrap(GitChanges.preview(deleted, cancellation: token).rows.first { $0.changed })
        XCTAssertEqual(row.oldText, "delete")
        XCTAssertNil(row.newLine)
    }

    func testConflictParserAndNoNewlineMarkers() throws {
        let entries = try GitChanges.parseStatus("UU conflict.kt\0AA other.kt\0", repository: "/example")
        XCTAssertTrue(entries.allSatisfy { $0.area == .conflict })
        XCTAssertFalse(try GitChanges.preview(entries[0], cancellation: token).notice.isEmpty)
        let preview = try GitChanges.parsePatch("@@ -1 +1 @@\n-old\n\\ No newline at end of file\n+new\n\\ No newline at end of file\n")
        XCTAssertEqual(preview.rows.compactMap(\.oldLine), [1])
        XCTAssertEqual(preview.rows.compactMap(\.newLine), [1])
        XCTAssertEqual(preview.rows.filter { $0.oldText.hasPrefix("\\") }.count, 2)
    }

    func testLinkedWorktreeAndNonRepositoryRoots() throws {
        let root = try repository()
        try write(root, "Example.kt", "original\n")
        try commit(root)
        let linked = root.deletingLastPathComponent().appendingPathComponent("adby-linked-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: linked) }
        try git(root, ["worktree", "add", "-q", "-b", "fixture", linked.path])
        try write(linked, "Example.kt", "linked\n")
        let invalid = root.appendingPathComponent("missing").path
        let snapshot = try GitChanges.scan(roots: [root.path, linked.path, invalid], cancellation: token)
        XCTAssertEqual(snapshot.repositories.count, 2)
        XCTAssertEqual(snapshot.unavailableRoots, [invalid])
        XCTAssertEqual(snapshot.entries.count, 1)
        XCTAssertEqual(try GitChanges.preview(snapshot.entries[0], cancellation: token).rows.first { $0.changed }?.newText, "linked")
    }

    func testUnsupportedUntrackedInputsLimitsAndCancellation() throws {
        let root = try repository()
        try write(root, "binary", "a\0b")
        try write(root, "huge", String(repeating: "x", count: 1_048_577))
        try FileManager.default.createSymbolicLink(atPath: root.path + "/link", withDestinationPath: "/etc/hosts")
        let entries = try GitChanges.scan(roots: [root.path], cancellation: token).entries
        for entry in entries { XCTAssertThrowsError(try GitChanges.preview(entry, cancellation: token), entry.path) }
        XCTAssertThrowsError(try GitChanges.parsePatch(String(repeating: "x", count: 16_385)))
        XCTAssertThrowsError(try GitChanges.parsePatch(String(repeating: "\n", count: 20_001)))
        let cancelled = CommandCancellation(); cancelled.cancel()
        XCTAssertThrowsError(try GitChanges.scan(roots: [root.path], cancellation: cancelled))
    }

    func testCRLFAndMultipleHunksKeepExactLineNumbers() throws {
        let root = try repository()
        try git(root, ["config", "core.autocrlf", "false"])
        try write(root, "Example.kt", "first\r\nsecond\r\n")
        var snapshot = try GitChanges.scan(roots: [root.path], cancellation: token)
        var preview = try GitChanges.preview(XCTUnwrap(snapshot.entries.first), cancellation: token)
        XCTAssertEqual(preview.rows.map(\.newText), ["first\r", "second\r"])
        try git(root, ["add", "."])
        try write(root, "Example.kt", "first\r\nupdated\r\n")
        snapshot = try GitChanges.scan(roots: [root.path], cancellation: token)
        let entry = try XCTUnwrap(snapshot.entries.first { $0.area == .unstaged })
        preview = try GitChanges.preview(entry, cancellation: token)
        XCTAssertEqual(preview.rows.first { $0.changed }?.newText, "updated\r")
        XCTAssertEqual(preview.rows.first { $0.changed }?.newLine, 2)
        let multi = try GitChanges.parsePatch("@@ -2,2 +2,2 @@\n same\n-old\n+new\n@@ -20 +20,2 @@\n same\n+added\n")
        XCTAssertEqual(multi.rows.compactMap(\.newLine), [2, 3, 20, 21])
        XCTAssertEqual(multi.rows.compactMap(\.oldLine), [2, 3, 20])
    }
}
#endif
