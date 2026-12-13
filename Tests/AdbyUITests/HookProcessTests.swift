#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

final class HookProcessTests: XCTestCase {
    func testPrePushHookCanAskAndApproveInApp() throws {
        let (root, bare) = try remoteFixture()
        try write(root, "Example.kt", "second\n")
        try git(root, ["add", "."])
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        let head = try git(root, ["rev-parse", "HEAD"])
        try hook(root, "pre-push", """
        echo 'REVIEW: fixture approved'
        printf 'Push? (y/N) ' > /dev/tty
        read answer < /dev/tty
        case "$answer" in y|Y|yes|YES) exit 0;; *) echo 'declined by fixture' >&2; exit 1;; esac
        """)
        let target = try GitActions.preparePush(repository: root.path)
        let (result, output) = push(target)
        XCTAssertTrue(result.succeeded, result.output)
        XCTAssertTrue(output.contains("REVIEW: fixture approved"))
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), head)
    }

    func testPrePushHookCanDeclineInApp() throws {
        let (root, bare) = try remoteFixture()
        let old = try git(bare, ["rev-parse", "refs/heads/main"])
        try write(root, "Example.kt", "second\n")
        try git(root, ["add", "."])
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try hook(root, "pre-push", """
        printf 'Push? (y/N) ' > /dev/tty
        read answer < /dev/tty
        case "$answer" in y|Y|yes|YES) exit 0;; *) echo 'declined by fixture' >&2; exit 1;; esac
        """)
        let target = try GitActions.preparePush(repository: root.path)
        let (result, output) = push(target, answer: "n")
        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(output.contains("declined by fixture"))
        XCTAssertEqual(try git(bare, ["rev-parse", "refs/heads/main"]), old)
    }

    func testHookStopAndTimeoutAreReported() throws {
        let root = try repository()
        try write(root, "Example.kt", "base\n")
        try git(root, ["add", "."])
        try hook(root, "pre-commit", "echo started; sleep 30")
        let target = commitArguments()
        let process = HookProcess(repository: root.path, environment: environment())
        let semaphore = DispatchSemaphore(value: 0)
        let outcome = Box<HookProcess.Outcome?>(nil)
        process.onExit = { value in outcome.value = value; semaphore.signal() }
        DispatchQueue.global().async {
            _ = process.run(arguments: target, timeout: 30)
        }
        // Give the hook time to start, then stop it.
        XCTAssertEqual(semaphore.wait(timeout: .now() + 0.8), .timedOut)
        process.stop()
        XCTAssertNotEqual(semaphore.wait(timeout: .now() + 10), .timedOut)
        XCTAssertEqual(outcome.value?.cancelled, true)
        XCTAssertEqual(outcome.value?.code, 130)
    }

    func testInteractiveTimeoutKillsTheHook() throws {
        let root = try repository()
        try write(root, "Example.kt", "base\n")
        try git(root, ["add", "."])
        try hook(root, "pre-commit", "sleep 30")
        let process = HookProcess(repository: root.path, environment: environment())
        let outcome = process.run(arguments: commitArguments(), timeout: 0.5)
        XCTAssertEqual(outcome.timedOut, true)
        XCTAssertEqual(outcome.code, 124)
    }

    func testHookOutputRedactsRemoteURLs() throws {
        let root = try repository()
        try write(root, "Example.kt", "base\n")
        try git(root, ["add", "."])
        try hook(root, "pre-commit", "echo 'https://user:secret@example.com/repo'")
        let process = HookProcess(repository: root.path, environment: environment())
        let outcome = process.run(arguments: commitArguments(), timeout: 20)
        XCTAssertEqual(outcome.code, 0)
        XCTAssertTrue(outcome.text.contains("<remote URL>"))
        XCTAssertFalse(outcome.text.contains("secret"))
    }

    private final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    private func push(_ target: GitActions.PushTarget, answer: String = "y") -> (GitActions.Result, String) {
        let process = HookProcess(repository: target.repository, environment: environment())
        let output = Box("")
        let answered = Box(false)
        process.onOutput = { text, _ in
            output.value = text
            let shouldAnswer = !answered.value && text.contains("Push? (y/N)")
            if shouldAnswer { answered.value = true }
            if shouldAnswer { process.send(answer + "\n") }
        }
        let result = GitActions.push(target, skipPrePushHook: false,
                                     execute: { _, arguments, timeout in
            let outcome = process.run(arguments: arguments, timeout: timeout)
            return (outcome.code, outcome.text)
        })
        return (result, output.value)
    }

    private func commitArguments() -> [String] {
        ["commit", "--message", "fixture"]
    }

    private func environment() -> [String: String] {
        var value = ProcessInfo.processInfo.environment
        value["PATH"] = PageInspectorModel.augmentedPATH(environment: value)
        return value
    }

    private func repository() throws -> URL {
        let root = try directory()
        try git(root, ["init", "-q", "-b", "main"])
        try git(root, ["config", "core.hooksPath", root.appendingPathComponent(".git/hooks").path])
        try git(root, ["config", "push.pushOption", ""])
        return root
    }

    private func remoteFixture() throws -> (URL, URL) {
        let root = try repository(), bare = try directory()
        try git(bare, ["init", "--bare", "-q"])
        try write(root, "Example.kt", "first\n")
        try git(root, ["add", "."])
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try git(root, ["remote", "add", "origin", bare.path])
        try git(root, ["push", "-q", "-u", "origin", "main"])
        return (root, bare)
    }

    private let message = "Fixture commit\n\nCo-authored-by: Example Bot <bot@example.com>"

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-hook-process-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func write(_ root: URL, _ name: String, _ text: String) throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    private func hook(_ root: URL, _ name: String, _ body: String) throws {
        let path = root.appendingPathComponent(".git/hooks").appendingPathComponent(name)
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
