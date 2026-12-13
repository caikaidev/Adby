#if os(macOS)
import XCTest
@testable import AdbyCore

final class GitHooksTests: XCTestCase {
    func testExecutableHookInsideRepositoryIsDetected() throws {
        let root = try repository()
        try configure(root, root.appendingPathComponent(".git/hooks").path)
        try hook(root, "pre-push", "exit 0")
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.pushNames),
                       .hooks(["pre-push"]))
    }

    func testMissingAndNonExecutableHooksAreNone() throws {
        let root = try repository()
        let hooks = root.appendingPathComponent(".git/hooks")
        try configure(root, hooks.path)
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.pushNames), .none)
        let path = hooks.appendingPathComponent("pre-push")
        try "#!/bin/sh\nexit 0\n".write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.pushNames), .none)
    }

    func testOutsideHooksPathIsUnknownWithoutReadingIt() throws {
        let root = try repository(), outside = try directory()
        let path = outside.appendingPathComponent("pre-push")
        try "#!/bin/sh\nexit 0\n".write(to: path, atomically: true, encoding: .utf8)
        // A non-executable hook proves detection did not inspect its contents;
        // the lexical check must also reject it before metadata is touched.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        try configure(root, outside.path)
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.pushNames), .unknown)
    }

    func testHookSymlinkOutsideRepositoryIsUnknown() throws {
        let root = try repository(), outside = try directory()
        let target = outside.appendingPathComponent("pre-push")
        try "#!/bin/sh\nexit 0\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        let hooks = root.appendingPathComponent(".git/hooks")
        try configure(root, hooks.path)
        try FileManager.default.createSymbolicLink(at: hooks.appendingPathComponent("pre-push"),
                                                   withDestinationURL: target)
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.pushNames), .unknown)
    }

    func testDevNullDisablesHooks() throws {
        let root = try repository()
        try configure(root, "/dev/null")
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.pushNames), .none)
    }

    func testLinkedWorktreeDoesNotReadTheMainCheckoutHooks() throws {
        let root = try repository()
        try configure(root, root.appendingPathComponent(".git/hooks").path)
        try hook(root, "pre-push", "exit 0")
        try "base\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "."])
        try git(root, ["commit", "-q", "--no-verify", "-m", "fixture"])
        let worktree = try directory().appendingPathComponent("worktree")
        try git(root, ["worktree", "add", "-q", "-b", "review-worktree", worktree.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree.appendingPathComponent(".git").path))
        XCTAssertEqual(GitHooks.availability(repository: worktree.path, names: GitHooks.pushNames), .unknown)
    }

    func testCommitHooksAreDetectedSeparately() throws {
        let root = try repository()
        try configure(root, root.appendingPathComponent(".git/hooks").path)
        try hook(root, "pre-commit", "exit 0")
        try hook(root, "pre-push", "exit 0")
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.commitNames),
                       .hooks(["pre-commit"]))
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.pushNames),
                       .hooks(["pre-push"]))
    }

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-hooks-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func repository() throws -> URL {
        let root = try directory()
        try git(root, ["init", "-q", "-b", "main"])
        return root
    }

    private func configure(_ root: URL, _ hooksPath: String) throws {
        try git(root, ["config", "core.hooksPath", hooksPath])
    }

    private func hook(_ root: URL, _ name: String, _ body: String) throws {
        let path = root.appendingPathComponent(".git/hooks").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try ("#!/bin/sh\n" + body + "\n").write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }

    @discardableResult private func git(_ root: URL, _ args: [String]) throws -> String {
        let (code, output) = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                               environment: ProcessInfo.processInfo.environment, timeout: 10)
        guard code == 0 else {
            XCTFail("Fixture Git command failed: \(args.first ?? "")")
            throw NSError(domain: "FixtureGit", code: Int(code))
        }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}
#endif
