#if os(macOS)
import XCTest
@testable import AdbyCore

final class GitActionsTests: XCTestCase {
    private func entry(_ root: URL, _ path: String, _ area: GitChanges.Area) throws -> GitChanges.Entry {
        try XCTUnwrap(GitChanges.scan(roots: [root.path], cancellation: CommandCancellation())
            .entries.first { $0.path == path && $0.area == area })
    }

    func testFileActionsPreserveOtherFilesAndRollbackWholeFile() throws {
        let root = try repository()
        try staged(root, "base\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try write(root, "Other.kt", "other\n")
        try git(root, ["add", "Other.kt"])
        try write(root, "Example.kt", "stage me\n")
        XCTAssertTrue(GitActions.perform(.add, entry: try entry(root, "Example.kt", .unstaged)).succeeded)
        try write(root, "Example.kt", "keep working\n")
        XCTAssertTrue(GitActions.perform(.unstage, entry: try entry(root, "Example.kt", .staged)).succeeded)
        XCTAssertEqual(try git(root, ["show", ":Example.kt"]), "base")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Example.kt")), "keep working\n")
        XCTAssertTrue(GitActions.perform(.add, entry: try entry(root, "Example.kt", .unstaged)).succeeded)
        try write(root, "Example.kt", "discard working\n")
        XCTAssertTrue(GitActions.perform(.rollback, entry: try entry(root, "Example.kt", .staged)).succeeded)
        XCTAssertEqual(try git(root, ["show", ":Example.kt"]), "base")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Example.kt")), "base\n")
        XCTAssertEqual(try git(root, ["show", ":Other.kt"]), "other")
        try FileManager.default.removeItem(at: root.appendingPathComponent("Example.kt"))
        XCTAssertTrue(GitActions.perform(.add, entry: try entry(root, "Example.kt", .unstaged)).succeeded)
        XCTAssertTrue(GitActions.perform(.rollback, entry: try entry(root, "Example.kt", .staged)).succeeded)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Example.kt")), "base\n")
    }

    func testNewFilesAreKeptIncludingUnbornHeadAndLiteralPaths() throws {
        for committed in [false, true] {
            let root = try repository()
            if committed {
                try staged(root, "base\n")
                XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
            }
            for path in [":(glob)*.kt", "-leading.kt", "中文\n file.kt"] {
                try write(root, path, "new\n")
                let untracked = try entry(root, path, .untracked)
                XCTAssertFalse(GitActions.perform(.rollback, entry: untracked).succeeded)
                XCTAssertTrue(GitActions.perform(.add, entry: untracked).succeeded)
                XCTAssertTrue(GitActions.perform(.unstage, entry: try entry(root, path, .staged)).succeeded)
                XCTAssertTrue(GitActions.perform(.add, entry: try entry(root, path, .untracked)).succeeded)
                try write(root, path, "new working\n")
                XCTAssertTrue(GitActions.perform(.rollback, entry: try entry(root, path, .staged)).succeeded)
                XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path)), "new working\n")
                XCTAssertNotNil(try entry(root, path, .untracked))
            }
        }
    }

    func testFileActionsRejectStalePathsAndDirectoryReplacement() throws {
        let root = try repository()
        try staged(root, "base\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try write(root, "Example.kt", "edit\n")
        let stale = try entry(root, "Example.kt", .unstaged)
        try write(root, "Example.kt", "base\n")
        XCTAssertFalse(GitActions.perform(.rollback, entry: stale).succeeded)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Example.kt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Example.kt"), withIntermediateDirectories: false)
        try write(root, "Example.kt/child", "preserve\n")
        let before = try Data(contentsOf: root.appendingPathComponent(".git/index"))
        for entry in try GitChanges.scan(roots: [root.path], cancellation: CommandCancellation()).entries {
            for action: GitActions.FileAction in [.add, .unstage, .rollback] {
                XCTAssertFalse(GitActions.perform(action, entry: entry).succeeded)
            }
        }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(".git/index")), before)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Example.kt/child")), "preserve\n")
    }

    private let message = "Add fixture\n\nCo-authored-by: Example Bot <bot@example.com>"
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-actions-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func repository() throws -> URL {
        let root = try directory()
        try git(root, ["init", "-q", "-b", "main"])
        // Isolate fixture behavior from personal hooks and hosted push options,
        // while preserving the environment's configured author identity.
        try git(root, ["config", "core.hooksPath", root.appendingPathComponent(".git/hooks").path])
        try git(root, ["config", "push.pushOption", ""])
        return root
    }
    @discardableResult private func git(_ root: URL, _ args: [String]) throws -> String {
        let (code, output) = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                              environment: ProcessInfo.processInfo.environment, timeout: 10)
        guard code == 0 else {
            XCTFail("Git fixture failed: \(args.first ?? "")")
            throw GitActions.Failure(message: "Check fixture Git setup and configured identity.")
        }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
    private func write(_ root: URL, _ name: String, _ text: String) throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    private func staged(_ root: URL, _ text: String) throws {
        try write(root, "Example.kt", text)
        try git(root, ["add", "Example.kt"])
    }
    private func hook(_ root: URL, _ name: String, _ body: String) throws {
        let hooks = root.appendingPathComponent(".git/hooks")
        try git(root, ["config", "core.hooksPath", hooks.path])
        let path = hooks.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body + "\n").write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }
    private func remoteFixture() throws -> (URL, URL) {
        let root = try repository(), bare = try directory()
        try git(bare, ["init", "--bare", "-q"])
        try staged(root, "first\n")
        let result = GitActions.commit(repository: root.path, message: message)
        XCTAssertTrue(result.succeeded, result.output)
        try git(root, ["remote", "add", "origin", bare.path])
        try git(root, ["push", "-q", "-u", "origin", "main"])
        return (root, bare)
    }

    func testCommitOnlyUsesIndexAndPreservesLiteralMessage() throws {
        let root = try repository()
        try staged(root, "staged\n")
        try write(root, "Example.kt", "unstaged\n")
        try write(root, "untracked.kt", "untracked\n")
        let literal = "-fixture 'quote' $(not-a-command)\n\nBody\n\n" + message
        let result = GitActions.commit(repository: root.path, message: literal)
        XCTAssertTrue(result.succeeded, result.output)
        XCTAssertEqual(try git(root, ["show", "HEAD:Example.kt"]), "staged")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Example.kt")), "unstaged\n")
        XCTAssertEqual(try git(root, ["log", "-1", "--format=%B"]), literal)
        let changes = try GitChanges.scan(roots: [root.path], cancellation: CommandCancellation()).entries
        XCTAssertTrue(changes.contains { $0.path == "untracked.kt" && $0.area == .untracked })
        XCTAssertTrue(changes.contains { $0.path == "Example.kt" && $0.area == .unstaged })
        XCTAssertFalse(changes.contains { $0.area == .staged })
        XCTAssertFalse(GitActions.commit(repository: root.path, message: message).succeeded)
    }

    func testCommitRejectsBlankAndHonorsFailingHooks() throws {
        let root = try repository()
        try staged(root, "staged\n")
        for text in [" \n", "bad\0message", String(repeating: "x", count: 65_537)] {
            XCTAssertFalse(GitActions.commit(repository: root.path, message: text).succeeded)
        }
        try hook(root, "pre-commit", "echo 'fixture pre-commit rejected' >&2\nexit 1")
        let result = GitActions.commit(repository: root.path, message: message)
        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.output.contains("fixture pre-commit rejected"))
        XCTAssertEqual(try git(root, ["diff", "--cached", "--name-only"]), "Example.kt")
    }

    func testSelectedCommitIncludesWorkingTreeAndPreservesUnselectedIndex() throws {
        let root = try repository()
        try staged(root, "base\n")
        try write(root, "Other.kt", "base other\n")
        try git(root, ["add", "."])
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try staged(root, "partially staged\n")
        try write(root, "Example.kt", "complete selected file\n")
        try write(root, "Other.kt", "staged other\n")
        try git(root, ["add", "Other.kt"])
        try write(root, "Other.kt", "unstaged other\n")
        try write(root, "New.kt", "new selected\n")
        try write(root, "Untouched.kt", "leave untracked\n")
        let result = GitActions.commitSelected(repository: root.path, message: message, paths: ["Example.kt", "New.kt"])
        XCTAssertTrue(result.succeeded, result.output)
        XCTAssertEqual(try git(root, ["show", "HEAD:Example.kt"]), "complete selected file")
        XCTAssertEqual(try git(root, ["show", "HEAD:New.kt"]), "new selected")
        XCTAssertEqual(try git(root, ["show", "HEAD:Other.kt"]), "base other")
        XCTAssertEqual(try git(root, ["show", ":Other.kt"]), "staged other")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Other.kt")), "unstaged other\n")
        XCTAssertEqual(try git(root, ["diff", "--cached", "--name-only"]), "Other.kt")
        XCTAssertEqual(try git(root, ["ls-files", "--others", "--exclude-standard"]), "Untouched.kt")
    }

    func testSelectedInitialCommitPreservesOtherStagedFilesAndLiteralPaths() throws {
        let root = try repository()
        try staged(root, "leave staged\n")
        let paths = [":(glob)*.kt", "-leading.kt", "space file.kt", "中文\nfile.kt"]
        for path in paths { try write(root, path, "selected\n") }
        let result = GitActions.commitSelected(repository: root.path, message: message, paths: paths)
        XCTAssertTrue(result.succeeded, result.output)
        let tree = try git(root, ["ls-tree", "-rz", "--name-only", "HEAD"])
        XCTAssertEqual(Set(tree.split(separator: "\0").map(String.init)), Set(paths))
        XCTAssertEqual(try git(root, ["diff", "--cached", "--name-only"]), "Example.kt")
        XCTAssertEqual(try git(root, ["show", ":Example.kt"]), "leave staged")
    }

    func testSelectedRenameCommitsBothPathsAndPreservesUnselectedIndex() throws {
        for stagedRename in [true, false] {
            let root = try repository()
            let source = "old ringtone.mp3", destination = "new ringtone.mp3"
            try write(root, source, "ringtone\n")
            try git(root, ["add", "--", source])
            XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
            if stagedRename {
                try git(root, ["mv", "--", source, destination])
            } else {
                try FileManager.default.moveItem(at: root.appendingPathComponent(source),
                                                 to: root.appendingPathComponent(destination))
            }
            try staged(root, "leave staged\n")

            let result = GitActions.commitSelected(repository: root.path, message: message,
                                                   paths: [source, destination])
            XCTAssertTrue(result.succeeded, result.output)
            XCTAssertEqual(try git(root, ["ls-tree", "--name-only", "HEAD"]), destination)
            XCTAssertEqual(try git(root, ["show", "HEAD:\(destination)"]), "ringtone")
            XCTAssertEqual(try git(root, ["diff", "--cached", "--name-only"]), "Example.kt")
            XCTAssertEqual(try git(root, ["show", ":Example.kt"]), "leave staged")
        }
    }

    func testSelectedDeletionAndFailureKeepUnselectedStages() throws {
        let root = try repository()
        try staged(root, "to delete\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try write(root, "Other.kt", "leave staged\n")
        try git(root, ["add", "Other.kt"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("Example.kt"))
        let deleted = GitActions.commitSelected(repository: root.path, message: message, paths: ["Example.kt"])
        XCTAssertTrue(deleted.succeeded, deleted.output)
        XCTAssertEqual(try git(root, ["ls-tree", "--name-only", "HEAD"]), "")
        XCTAssertEqual(try git(root, ["show", ":Other.kt"]), "leave staged")
        try write(root, "New.kt", "keep after failure\n")
        try hook(root, "pre-commit", "echo fixture-rejected >&2\nexit 1")
        let head = try git(root, ["rev-parse", "HEAD"])
        let failed = GitActions.commitSelected(repository: root.path, message: message, paths: ["New.kt"])
        XCTAssertFalse(failed.succeeded)
        XCTAssertTrue(failed.output.contains("fixture-rejected"))
        XCTAssertEqual(try git(root, ["rev-parse", "HEAD"]), head)
        XCTAssertEqual(try git(root, ["show", ":New.kt"]), "keep after failure")
        XCTAssertEqual(try git(root, ["show", ":Other.kt"]), "leave staged")
    }

    func testSelectedCommitRejectsEmptyInvalidAndStalePathsWithoutTouchingIndex() throws {
        let root = try repository()
        try staged(root, "staged\n")
        let before = try Data(contentsOf: root.appendingPathComponent(".git/index"))
        for paths in [[], ["../escape"], ["/absolute"], [".git/config"], ["bad\0path"], ["missing.kt"]] {
            XCTAssertFalse(GitActions.commitSelected(repository: root.path, message: message, paths: paths).succeeded)
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(".git/index")), before)
        }
    }

    func testFileDirectoryReplacementCannotSilentlyIncludeUncheckedChildren() throws {
        let root = try repository()
        try staged(root, "was a file\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Example.kt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Example.kt"), withIntermediateDirectories: false)
        try write(root, "Example.kt/Child.kt", "now a directory\n")
        let before = try Data(contentsOf: root.appendingPathComponent(".git/index"))
        let head = try git(root, ["rev-parse", "HEAD"])
        for paths in [["Example.kt"], ["Example.kt/Child.kt"]] {
            let result = GitActions.commitSelected(repository: root.path, message: message, paths: paths)
            XCTAssertFalse(result.succeeded, "A prefix pathspec must not stage or commit unchecked files")
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(".git/index")), before)
            XCTAssertEqual(try git(root, ["rev-parse", "HEAD"]), head)
        }
        let result = GitActions.commitSelected(repository: root.path, message: message,
                                               paths: ["Example.kt", "Example.kt/Child.kt"])
        XCTAssertTrue(result.succeeded, result.output)
        XCTAssertEqual(try git(root, ["ls-tree", "-r", "--name-only", "HEAD"]), "Example.kt/Child.kt")
        try FileManager.default.removeItem(at: root.appendingPathComponent("Example.kt"))
        try write(root, "Example.kt", "back to a file\n")
        let reverse = GitActions.commitSelected(repository: root.path, message: message,
                                                paths: ["Example.kt", "Example.kt/Child.kt"])
        XCTAssertTrue(reverse.succeeded, reverse.output)
        XCTAssertEqual(try git(root, ["show", "HEAD:Example.kt"]), "back to a file")
    }

    func testPushHookRunsByDefaultAndCanBeSkippedExplicitly() throws {
        let (root, bare) = try remoteFixture()
        let old = try git(bare, ["rev-parse", "refs/heads/main"])
        try staged(root, "second\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        let head = try git(root, ["rev-parse", "HEAD"])
        try hook(root, "pre-push", "echo 'fixture pre-push rejected' >&2\nexit 1")
        let target = try GitActions.preparePush(repository: root.path)
        XCTAssertEqual(target.remote, "origin")
        XCTAssertEqual(target.remoteRef, "refs/heads/main")
        let rejected = GitActions.push(target, skipPrePushHook: false)
        XCTAssertFalse(rejected.succeeded)
        XCTAssertTrue(rejected.output.contains("fixture pre-push rejected"))
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), old)
        let pushed = GitActions.push(target, skipPrePushHook: true)
        XCTAssertTrue(pushed.succeeded, pushed.output)
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), head)
        XCTAssertEqual(try git(root, ["rev-parse", "HEAD"]), head, "Push must not create a commit")
    }

    func testPushNeverMirrorsTagsOrOtherBranchesAndRejectsStaleConfirmation() throws {
        let (root, bare) = try remoteFixture()
        let stale = try GitActions.preparePush(repository: root.path)
        try staged(root, "second\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        XCTAssertFalse(GitActions.push(stale, skipPrePushHook: false).succeeded)
        try git(root, ["branch", "do-not-push"])
        try git(root, ["tag", "do-not-push"])
        try git(root, ["config", "remote.origin.mirror", "true"])
        try git(root, ["config", "push.followTags", "true"])
        let target = try GitActions.preparePush(repository: root.path)
        let result = GitActions.push(target, skipPrePushHook: false)
        XCTAssertTrue(result.succeeded, result.output)
        XCTAssertEqual(try git(bare, ["for-each-ref", "--format=%(refname)"]), "refs/heads/main")
    }

    func testFirstPushConfirmsSameNameBranchAndSetsUpstreamOnlyOnSuccess() throws {
        let (root, bare) = try remoteFixture()
        try git(root, ["switch", "-c", "feature/first-push"])
        let target = try GitActions.preparePush(repository: root.path)
        XCTAssertEqual(target.remote, "origin")
        XCTAssertEqual(target.remoteRef, "refs/heads/feature/first-push")
        XCTAssertEqual(try git(root, ["for-each-ref", "--format=%(upstream)", "refs/heads/feature/first-push"]), "")
        XCTAssertEqual(try git(bare, ["for-each-ref", "--format=%(refname)", "refs/heads/feature/first-push"]), "")
        try hook(root, "pre-push", "exit 1")
        XCTAssertFalse(GitActions.push(target, skipPrePushHook: false).succeeded)
        XCTAssertEqual(try git(root, ["for-each-ref", "--format=%(upstream)", "refs/heads/feature/first-push"]), "")
        let result = GitActions.push(target, skipPrePushHook: true)
        XCTAssertTrue(result.succeeded, result.output)
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/feature/first-push"]), target.head)
        XCTAssertEqual(try git(root, ["rev-parse", "--abbrev-ref", "@{upstream}"]), "origin/feature/first-push")
    }

    func testFirstPushUsesSoleRemoteAndRejectsAmbiguousOrChangedTargets() throws {
        let (root, bare) = try remoteFixture()
        try git(root, ["remote", "rename", "origin", "company"])
        try git(root, ["switch", "-c", "feature/new"])
        let target = try GitActions.preparePush(repository: root.path)
        XCTAssertEqual(target.remote, "company")
        try git(root, ["remote", "add", "second", bare.path])
        XCTAssertThrowsError(try GitActions.preparePush(repository: root.path))
        XCTAssertFalse(GitActions.push(target, skipPrePushHook: false).succeeded)
        try git(root, ["remote", "rename", "second", "origin"])
        XCTAssertEqual(try GitActions.preparePush(repository: root.path).remote, "origin")
        XCTAssertFalse(GitActions.push(target, skipPrePushHook: false).succeeded)
    }

    func testMissingRemoteDetachedAndChangedRemoteAreRejected() throws {
        let root = try repository()
        try staged(root, "first\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        XCTAssertThrowsError(try GitActions.preparePush(repository: root.path))
        try git(root, ["switch", "--detach"])
        XCTAssertThrowsError(try GitActions.preparePush(repository: root.path))
        let (tracked, _) = try remoteFixture(), another = try directory()
        try git(another, ["init", "--bare", "-q"])
        let target = try GitActions.preparePush(repository: tracked.path)
        try git(tracked, ["remote", "set-url", "origin", another.path])
        XCTAssertFalse(GitActions.push(target, skipPrePushHook: false).succeeded)
        try git(tracked, ["remote", "set-url", "--add", "--push", "origin", another.path])
        try git(tracked, ["remote", "set-url", "--add", "--push", "origin", root.path])
        XCTAssertThrowsError(try GitActions.preparePush(repository: tracked.path))
    }

    func testGitDiagnosticsRedactAuthenticatedURLs() {
        let output = GitActions.safeOutput("fatal https://user:secret@example.com/repo?token=private\nssh://user@example.com/repo")
        XCTAssertFalse(output.contains("secret"))
        XCTAssertFalse(output.contains("private"))
        XCTAssertFalse(output.contains("user@"))
    }

    func testPushRejectsNonFastForwardWithoutForce() throws {
        let (root, bare) = try remoteFixture()
        try git(root, ["switch", "-c", "other"])
        try staged(root, "remote update\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try git(root, ["push", "-q", "origin", "HEAD:main"])
        let remoteHead = try git(bare, ["rev-parse", "refs/heads/main"])
        try git(root, ["switch", "main"])
        try staged(root, "divergent local update\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        let target = try GitActions.preparePush(repository: root.path)
        let result = GitActions.push(target, skipPrePushHook: false)
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), remoteHead)
    }

    func testSkipPrePushDoesNotBypassRemoteHook() throws {
        let (root, bare) = try remoteFixture()
        let old = try git(bare, ["rev-parse", "refs/heads/main"])
        try staged(root, "second\n")
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        let hooks = bare.appendingPathComponent("hooks")
        try git(bare, ["config", "core.hooksPath", hooks.path])
        let receiver = hooks.appendingPathComponent("pre-receive")
        try "#!/bin/sh\necho fixture-remote-rejected >&2\nexit 1\n".write(to: receiver, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: receiver.path)
        let result = GitActions.push(try GitActions.preparePush(repository: root.path), skipPrePushHook: true)
        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.output.contains("fixture-remote-rejected"))
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), old)
    }
}
#endif
