#if os(macOS)
import AppKit
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class ChangesAutoRefreshTests: XCTestCase {
    private func sameDirectory(_ path: String, _ url: URL) -> Bool {
        URL(fileURLWithPath: path).resolvingSymlinksInPath() == url.resolvingSymlinksInPath()
    }
    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Automatic workspace update timed out", file: file, line: line)
    }

    private func git(_ root: URL, _ args: [String]) throws {
        let result = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                       environment: ProcessInfo.processInfo.environment, timeout: 10)
        guard result.0 == 0 else {
            XCTFail(String(decoding: result.1, as: UTF8.self))
            throw NSError(domain: "GitFixture", code: Int(result.0))
        }
    }

    func testAutomaticContentIndexStashAndWorktreeUpdates() async throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("repo"), worktree = base.appendingPathComponent("worktree")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try git(root, ["init", "-q"])
        let file = root.appendingPathComponent("sample.txt")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try git(root, ["add", "."])
        try git(root, ["commit", "-qm", "Add refresh fixture\n\nCo-authored-by: Example Bot <bot@example.com>"])
        try git(root, ["worktree", "add", "--detach", worktree.path])
        let model = ChangesModel()
        defer { model.cancel() }
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading && !model.repository.isEmpty }
        try "first\n".write(to: file, atomically: true, encoding: .utf8)
        try await waitUntil { model.preview.rows.contains { $0.newText == "first" } }
        model.select(try XCTUnwrap(model.selected))
        try await waitUntil { !model.loadingPreview }
        let identity = model.selected?.id
        try "other\n".write(to: file, atomically: true, encoding: .utf8)
        try await waitUntil { model.preview.rows.contains { $0.newText == "other" } }
        XCTAssertEqual(model.selected?.id, identity, "Content updates even when porcelain status is unchanged")
        XCTAssertNotNil(model.selected)
        model.refreshAutomatically()
        XCTAssertFalse(model.loadingPreview)
        XCTAssertTrue(model.preview.rows.contains { $0.newText == "other" })
        try git(root, ["add", "."])
        try await waitUntil { model.selected?.area == .staged }
        try git(root, ["stash", "push", "-qm", "refresh fixture"])
        try await waitUntil { model.snapshot.entries.isEmpty && model.selected == nil }
        try git(root, ["stash", "pop", "-q"])
        try await waitUntil { model.preview.rows.contains { $0.newText == "other" } }

        model.configure(roots: [worktree.path], active: true)
        try await waitUntil { !model.loading && sameDirectory(model.repository, worktree) }
        XCTAssertTrue(model.snapshot.entries.isEmpty)
        try "linked\n".write(to: worktree.appendingPathComponent("sample.txt"), atomically: true, encoding: .utf8)
        try await waitUntil { model.preview.rows.contains { $0.newText == "linked" } }
        model.configure(roots: [root.path], active: true)
        try await waitUntil { model.preview.rows.contains { $0.newText == "other" } }
        model.configure(roots: [base.path], active: true)
        try await waitUntil { !model.loading }
        XCTAssertTrue(model.repository.isEmpty)
        XCTAssertTrue(model.snapshot.entries.isEmpty)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading && model.preview.rows.contains { $0.newText == "other" } }
        let retainedID = try XCTUnwrap(model.selected?.id)
        model.configure(roots: [root.path], active: false)
        XCTAssertTrue(model.preview.rows.isEmpty)
        XCTAssertEqual(model.selected?.id, retainedID)
        try "hidden\n".write(to: file, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertTrue(model.preview.rows.isEmpty)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { model.preview.rows.contains { $0.newText == "hidden" } }
    }

    func testSelectedShellDirectoryWithoutOSCReporting() async throws {
        _ = NSApplication.shared
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let firstDirectory = base.appendingPathComponent("first")
        let secondDirectory = base.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: firstDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let workspace = TerminalWorkspace()
        defer { workspace.stopAll() }
        let first = workspace.sessions[0]
        let second = try XCTUnwrap(workspace.add())
        let env = ["SHELL": "/bin/sh", "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        first.controller.start(directory: firstDirectory.path, environment: env, serial: "")
        second.start(directory: secondDirectory.path, environment: env, serial: "")
        first.controller.changeDirectory(to: secondDirectory.path)
        try await waitUntil {
            first.controller.refreshCurrentDirectory()
            return sameDirectory(first.controller.currentDirectory, secondDirectory)
        }
        workspace.select(first.id)
        XCTAssertTrue(sameDirectory(workspace.active.currentDirectory, secondDirectory))
        first.controller.changeDirectory(to: firstDirectory.path)
        try await waitUntil {
            workspace.active.refreshCurrentDirectory()
            return sameDirectory(workspace.active.currentDirectory, firstDirectory)
        }
        workspace.select(workspace.sessions[1].id)
        XCTAssertTrue(sameDirectory(workspace.active.currentDirectory, secondDirectory))
        workspace.close(workspace.selectedID)
        XCTAssertTrue(sameDirectory(workspace.active.currentDirectory, firstDirectory))
    }
}
#endif
