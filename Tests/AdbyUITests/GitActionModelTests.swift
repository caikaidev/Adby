#if os(macOS)
import AppKit
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class GitActionModelTests: XCTestCase {
    func testFileMenuActionsAndRollbackConfirmation() async throws {
        let root = try repository(), model = ChangesModel()
        defer { model.cancel() }
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try "changed\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        let entry = try XCTUnwrap(model.snapshot.entries.first)
        XCTAssertTrue(model.canPerform(.add, entry: entry))
        XCTAssertFalse(model.canPerform(.unstage, entry: entry))
        model.requestRollback(entry)
        XCTAssertNotNil(model.pendingRollback)
        XCTAssertFalse(model.canPush)
        XCTAssertFalse(model.canPerform(.add, entry: entry))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Example.kt")), "changed\n")
        model.pendingRollback = nil // Cancel is read-only.
        model.performFileAction(.add, entry: entry)
        XCTAssertTrue(model.isPerformingAction)
        model.performFileAction(.add, entry: entry) // Duplicate click is ignored.
        try await waitUntil { !model.isPerformingAction && !model.loading }
        let staged = try XCTUnwrap(model.snapshot.entries.first { $0.area == .staged })
        XCTAssertTrue(model.canPerform(.unstage, entry: staged))
        model.requestRollback(staged)
        model.confirmRollback(staged)
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertTrue(model.snapshot.entries.isEmpty)
        XCTAssertEqual(model.actionResults[model.repository]?.succeeded, true)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Example.kt")), "staged\n")
    }

    private let message = "Commit fixture\n\nCo-authored-by: Example Bot <bot@example.com>"
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-action-model-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func repository() throws -> URL {
        let root = try directory()
        try git(root, ["init", "-q", "-b", "main"])
        try git(root, ["config", "core.hooksPath", root.appendingPathComponent(".git/hooks").path])
        try git(root, ["config", "push.pushOption", ""])
        try "staged\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "."])
        return root
    }
    @discardableResult private func git(_ root: URL, _ args: [String]) throws -> String {
        let (code, data) = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                            environment: ProcessInfo.processInfo.environment, timeout: 10)
        guard code == 0 else {
            XCTFail("Fixture Git command failed: \(args.first ?? "")")
            throw NSError(domain: "FixtureGit", code: Int(code))
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<700 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Git action did not finish")
    }
    private func hook(_ root: URL, _ text: String) throws {
        try hook(root, "pre-commit", text)
    }
    private func hook(_ root: URL, _ name: String, _ text: String) throws {
        let hooks = root.appendingPathComponent(".git/hooks")
        try git(root, ["config", "core.hooksPath", hooks.path])
        let path = hooks.appendingPathComponent(name)
        try ("#!/bin/sh\n" + text + "\n").write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }

    func testDraftsAreRepositoryScopedAndWritesSurviveHideAndProjectSwitch() async throws {
        let a = try repository(), b = try repository(), model = ChangesModel()
        try hook(a, "sleep 0.3\nexit 0")
        model.configure(roots: [a.path, b.path], active: true)
        try await waitUntil { !model.loading && model.snapshot.repositories.count == 2 }
        let ar = model.snapshot.repositories[0], br = model.snapshot.repositories[1]
        model.chooseRepository(ar); model.commitMessage = message
        XCTAssertEqual(model.status, L("%@ changes", 1))
        XCTAssertFalse(model.canCommit)
        model.setAllChecked(true)
        XCTAssertTrue(model.canCommit)
        model.chooseRepository(br); model.commitMessage = "Other repository draft"
        model.setAllChecked(true)
        model.chooseRepository(ar)
        XCTAssertEqual(model.commitMessage, message)
        XCTAssertEqual(model.checkedPaths, ["Example.kt"])
        model.commit()
        XCTAssertTrue(model.isPerformingAction)
        model.commit() // A second click must not schedule another write.
        model.configure(roots: [b.path], active: false)
        model.configure(roots: [b.path], active: true)
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(model.actionResults[ar]?.succeeded, true)
        XCTAssertEqual(model.commitMessage, "Other repository draft")
        XCTAssertEqual(model.checkedPaths, ["Example.kt"])
        XCTAssertEqual(try git(a, ["show", "HEAD:Example.kt"]), "staged")
        XCTAssertEqual(try git(b, ["diff", "--cached", "--name-only"]), "Example.kt")
        model.configure(roots: [a.path], active: true)
        try await waitUntil { !model.loading }
        XCTAssertEqual(model.commitMessage, "")
        XCTAssertTrue(model.checkedPaths.isEmpty)
        XCTAssertFalse(model.canCommit)
        model.cancel()
    }

    func testHookFailureRetainsMessageAndAllowsExplicitRetry() async throws {
        let root = try repository(), model = ChangesModel()
        try hook(root, "printf x >> .git/hook-count\necho fixture-rejected >&2\nexit 1")
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        model.commitMessage = message
        model.setAllChecked(true)
        let repository = model.repository
        model.commit(); model.commit()
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(model.commitMessage, message)
        XCTAssertEqual(model.checkedPaths, ["Example.kt"])
        XCTAssertEqual(model.actionResults[repository]?.succeeded, false)
        XCTAssertTrue(model.actionResults[repository]?.output.contains("fixture-rejected") == true)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(".git/hook-count")), "x")
        XCTAssertTrue(model.canCommit)
        model.commit()
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(".git/hook-count")), "xx")
        model.cancel()
    }

    func testChecksSyncAcrossAreasSurviveRefreshAndCommitOnlySelectedFiles() async throws {
        let root = try repository(), model = ChangesModel()
        defer { model.cancel() }
        try "full working tree\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try "new file\n".write(to: root.appendingPathComponent("New.kt"), atomically: true, encoding: .utf8)
        try "leave staged\n".write(to: root.appendingPathComponent("Other.kt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "Other.kt"])
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        model.commitMessage = message
        let unstaged = try XCTUnwrap(model.snapshot.entries.first { $0.path == "Example.kt" && $0.area == .unstaged })
        let staged = try XCTUnwrap(model.snapshot.entries.first { $0.path == "Example.kt" && $0.area == .staged })
        model.setChecked(true, entry: unstaged)
        XCTAssertEqual(model.checkedPaths, [staged.path])
        model.setChecked(false, entry: staged)
        XCTAssertTrue(model.checkedPaths.isEmpty)
        model.setAllChecked(true)
        XCTAssertEqual(model.checkedPaths.count, 3, "Count unique files, not staged/unstaged rows")
        XCTAssertTrue(model.allFilesChecked)
        model.setAllChecked(false)
        model.setChecked(true, entry: staged)
        model.setChecked(true, entry: try XCTUnwrap(model.snapshot.entries.first { $0.path == "New.kt" }))
        model.refresh()
        try await waitUntil { !model.loading }
        XCTAssertEqual(model.checkedPaths, ["Example.kt", "New.kt"])
        model.configure(roots: [root.path], active: false)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        XCTAssertEqual(model.checkedPaths, ["Example.kt", "New.kt"])
        model.commit()
        model.setAllChecked(true) // Writes freeze checkboxes as well as the message.
        XCTAssertEqual(model.checkedPaths, ["Example.kt", "New.kt"])
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(model.actionResults[model.repository]?.succeeded, true)
        XCTAssertTrue(model.checkedPaths.isEmpty)
        XCTAssertEqual(model.commitMessage, "")
        XCTAssertEqual(try git(root, ["show", "HEAD:Example.kt"]), "full working tree")
        XCTAssertEqual(try git(root, ["show", "HEAD:New.kt"]), "new file")
        XCTAssertEqual(try git(root, ["diff", "--cached", "--name-only"]), "Other.kt")
        try "temporary\n".write(to: root.appendingPathComponent("Gone.kt"), atomically: true, encoding: .utf8)
        model.refresh()
        try await waitUntil { !model.loading }
        model.setChecked(true, entry: try XCTUnwrap(model.snapshot.entries.first { $0.path == "Gone.kt" }))
        try FileManager.default.removeItem(at: root.appendingPathComponent("Gone.kt"))
        model.refresh()
        try await waitUntil { !model.loading }
        XCTAssertTrue(model.checkedPaths.isEmpty)
    }

    func testFirstPushRequiresConfirmationAndCancelLeavesUpstreamUnset() async throws {
        let root = try repository(), bare = try directory(), model = ChangesModel()
        defer { model.cancel() }
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try git(bare, ["init", "--bare", "-q"])
        try git(root, ["remote", "add", "origin", bare.path])
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        model.preparePush()
        try await waitUntil { !model.isPerformingAction }
        XCTAssertTrue(try XCTUnwrap(model.pendingPush).target.setsUpstream)
        XCTAssertNil(model.actionResults[model.repository])
        model.pendingPush = nil
        XCTAssertEqual(try git(root, ["for-each-ref", "--format=%(upstream)", "refs/heads/main"]), "")
        XCTAssertEqual(try git(bare, ["for-each-ref", "--format=%(refname)"]), "")
        model.preparePush()
        try await waitUntil { !model.isPerformingAction }
        model.confirmPush(try XCTUnwrap(model.pendingPush))
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(model.actionResults[model.repository]?.succeeded, true)
        XCTAssertEqual(try git(root, ["rev-parse", "--abbrev-ref", "@{upstream}"]), "origin/main")
    }

    func testPushHookReviewAnswersWithoutTheTerminal() async throws {
        let root = try repository(), bare = try directory(), model = ChangesModel()
        defer { model.cancel() }
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try git(bare, ["init", "--bare", "-q"])
        try git(root, ["remote", "add", "origin", bare.path])
        try "second\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "."])
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try hook(root, "pre-push", """
        echo 'REVIEW: model fixture'
        printf 'Push? (y/N) ' > /dev/tty
        read answer < /dev/tty
        case "$answer" in y|Y|yes|YES) exit 0;; *) exit 1;; esac
        """)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        model.preparePush()
        try await waitUntil { !model.isPerformingAction && model.pendingPush != nil }
        model.confirmPush(try XCTUnwrap(model.pendingPush))
        let review = try XCTUnwrap(model.hookReview)
        XCTAssertTrue(review.isPresented, "A confirmed local pre-push hook opens the review")
        try await waitUntil { review.prompt == .yesNo }
        review.allow()
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(model.actionResults[model.repository]?.succeeded, true)
        XCTAssertTrue(review.output.contains("REVIEW: model fixture"))
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), try git(root, ["rev-parse", "HEAD"]))
        XCTAssertEqual(try git(root, ["rev-parse", "--abbrev-ref", "@{upstream}"]), "origin/main")
    }

    func testExternalHooksPathUsesPTYWithoutInspectingIt() async throws {
        let root = try repository(), bare = try directory(), model = ChangesModel()
        defer { model.cancel() }
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try git(bare, ["init", "--bare", "-q"])
        try git(root, ["remote", "add", "origin", bare.path])
        let external = try directory()
        let externalHook = external.appendingPathComponent("pre-push")
        try """
        echo 'REVIEW: external fixture'
        printf 'Push? (y/N) ' > /dev/tty
        read answer < /dev/tty
        case "$answer" in y|Y|yes|YES) exit 0;; *) exit 1;; esac
        """.write(to: externalHook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: externalHook.path)
        try git(root, ["config", "core.hooksPath", external.path])
        XCTAssertEqual(GitHooks.availability(repository: root.path, names: GitHooks.pushNames), .unknown)
        try "second\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "."])
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        model.preparePush()
        try await waitUntil { !model.isPerformingAction && model.pendingPush != nil }
        model.confirmPush(try XCTUnwrap(model.pendingPush))
        let review = try XCTUnwrap(model.hookReview)
        try await waitUntil { review.prompt == .yesNo }
        XCTAssertTrue(review.isPresented, "The prompt opens the review even for an external path")
        review.allow()
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(model.actionResults[model.repository]?.succeeded, true)
        XCTAssertTrue(review.output.contains("REVIEW: external fixture"))
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), try git(root, ["rev-parse", "HEAD"]))
    }

    func testCommitHookReviewDeclineKeepsDraftAndSelection() async throws {
        let root = try repository(), model = ChangesModel()
        defer { model.cancel() }
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try "changed\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try hook(root, "pre-commit", """
        printf 'Commit? (y/N) ' > /dev/tty
        read answer < /dev/tty
        case "$answer" in y|Y|yes|YES) exit 0;; *) echo 'fixture declined' >&2; exit 1;; esac
        """)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        model.commitMessage = message
        model.setAllChecked(true)
        model.commit()
        let review = try XCTUnwrap(model.hookReview)
        try await waitUntil { review.prompt == .yesNo }
        XCTAssertTrue(review.isPresented, "A commit prompt comes to the front")
        review.deny()
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(model.actionResults[model.repository]?.succeeded, false)
        XCTAssertEqual(model.commitMessage, message)
        XCTAssertEqual(model.checkedPaths, ["Example.kt"])
        XCTAssertTrue(review.wasDeclined)
        XCTAssertEqual(try git(root, ["show", "HEAD:Example.kt"]), "staged")
    }

    func testPushRequiresConfirmationKeepsDraftAndResetsSkipOption() async throws {
        let root = try repository(), bare = try directory(), model = ChangesModel()
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try git(bare, ["init", "--bare", "-q"])
        try git(root, ["remote", "add", "origin", bare.path])
        try git(root, ["push", "-q", "-u", "origin", "main"])
        let old = try git(bare, ["rev-parse", "refs/heads/main"])
        try "second\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "."])
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        XCTAssertTrue(model.canPush, "A clean repository can still have commits to push")
        model.commitMessage = "Do not commit this draft"
        model.skipPrePushHook = true
        model.preparePush()
        try await waitUntil { !model.isPerformingAction && model.pendingPush != nil }
        XCTAssertFalse(model.skipPrePushHook)
        XCTAssertTrue(model.pendingPush?.skipHook == true)
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), old)
        model.pendingPush = nil // Cancel without any push.
        model.preparePush()
        try await waitUntil { !model.isPerformingAction && model.pendingPush != nil }
        let confirmation = try XCTUnwrap(model.pendingPush)
        XCTAssertFalse(confirmation.skipHook)
        model.pendingPush = nil // SwiftUI may dismiss before invoking the button.
        model.confirmPush(confirmation)
        try await waitUntil { !model.isPerformingAction && !model.loading }
        XCTAssertEqual(model.actionResults[model.repository]?.succeeded, true)
        XCTAssertEqual(model.commitMessage, "Do not commit this draft")
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), try git(root, ["rev-parse", "HEAD"]))
        model.cancel()
    }
}
#endif
