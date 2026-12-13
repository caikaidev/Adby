#if os(macOS)
import XCTest
@testable import AdbyCore

final class GitWorktreesTests: XCTestCase {
    private var managedRoot: URL?

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-managed-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        managedRoot = root
        setenv("ADBY_WORKTREES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("ADBY_WORKTREES_ROOT")
        if let managedRoot { try? FileManager.default.removeItem(at: managedRoot) }
    }

    private func repository() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-worktrees-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try git(root, ["init", "-q", "-b", "main"])
        try git(root, ["config", "user.name", "Adby Tests"])
        try git(root, ["config", "user.email", "adby@example.invalid"])
        try "base\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "."])
        try git(root, ["commit", "-q", "-m", "fixture"])
        return root
    }

    @discardableResult
    private func git(_ root: URL, _ args: [String]) throws -> Data {
        let result = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                       environment: ProcessInfo.processInfo.environment, timeout: 20)
        guard result.0 == 0 else {
            XCTFail("Fixture Git command failed: \(args.joined(separator: " "))")
            throw GitWorktrees.Failure(message: "Fixture command failed")
        }
        return result.1
    }

    func testAddListStatusCopyAndRemoveKeepBranch() throws {
        let root = try repository()
        let branch = "adby/test-" + UUID().uuidString.prefix(8)
        let path = GitWorktrees.proposedPath(repository: root.path, branch: branch)
        addTeardownBlock { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path)) }
        try "ignored.properties\n.adby.json\nlocal.properties\nbuild/\n".write(
            to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "sdk.dir=/tmp\n".write(to: root.appendingPathComponent("local.properties"),
                                   atomically: true, encoding: .utf8)
        try git(root, ["add", ".gitignore"])
        try git(root, ["commit", "-q", "-m", "ignore local files"])

        let created = try GitWorktrees.add(repository: root.path, path: path, branch: branch,
                                           base: "HEAD", createBranch: true)
        XCTAssertEqual(GitWorktrees.canonical(created.path), GitWorktrees.canonical(path))
        XCTAssertEqual(created.branch, branch)
        XCTAssertFalse(created.isMain)

        let list = try GitWorktrees.list(repository: root.path)
        XCTAssertEqual(list.count, 2)
        XCTAssertTrue(list[0].isMain)
        XCTAssertEqual(list.filter { $0.branch == branch }.count, 1)

        XCTAssertTrue(try GitWorktrees.status(path: path).isClean)
        try "changed\n".write(to: URL(fileURLWithPath: path).appendingPathComponent("Example.kt"),
                               atomically: true, encoding: .utf8)
        XCTAssertFalse(try GitWorktrees.status(path: path).isClean)
        XCTAssertThrowsError(try GitWorktrees.remove(repository: root.path, path: path)) { error in
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }

        try git(URL(fileURLWithPath: path), ["checkout", "--", "Example.kt"])
        XCTAssertTrue(try GitWorktrees.status(path: path).isClean)

        let candidates = GitWorktrees.localCopyCandidates(repository: root.path)
        XCTAssertTrue(candidates.contains("local.properties"))
        XCTAssertTrue(candidates.contains(".adby.json") == false)
        try GitWorktrees.copyLocalFiles(repository: root.path, to: path, names: ["local.properties", "../escape"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/local.properties"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path + "/../escape"))

        try GitWorktrees.remove(repository: root.path, path: path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(try GitWorktrees.list(repository: root.path).contains { $0.branch == branch })
        let refs = try git(root, ["branch", "--list", branch])
        XCTAssertTrue(String(decoding: refs, as: UTF8.self).contains(branch))
    }

    func testBranchesReportCheckoutsAndRejectSecondCheckout() throws {
        let root = try repository()
        let branch = "adby/pick-" + UUID().uuidString.prefix(8)
        try git(root, ["branch", branch])

        let listed = try GitWorktrees.branches(repository: root.path)
        XCTAssertTrue(listed.contains { $0.name == "main" && $0.isCheckedOut })
        XCTAssertTrue(listed.contains { $0.name == branch && $0.canCheckOut })

        let path = GitWorktrees.proposedPath(repository: root.path, branch: branch)
        addTeardownBlock { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path)) }
        _ = try GitWorktrees.add(repository: root.path, path: path, branch: branch,
                                 base: "HEAD", createBranch: false)

        let after = try GitWorktrees.branches(repository: root.path)
        let entry = after.first { $0.name == branch }
        XCTAssertEqual(entry?.isCheckedOut, true)
        XCTAssertEqual(GitWorktrees.canonical(entry?.worktreePath ?? ""),
                       GitWorktrees.canonical(path))
        XCTAssertEqual(entry?.canCheckOut, false)

        XCTAssertThrowsError(try GitWorktrees.add(
            repository: root.path,
            path: GitWorktrees.proposedPath(repository: root.path, branch: branch + "-again"),
            branch: branch, base: "HEAD", createBranch: false))
    }

    func testFetchRefreshesAndPrunesRemoteBranches() throws {
        // A bare origin and a clone; a branch pushed after the clone only
        // appears through GitWorktrees.fetch, and deleting it upstream makes
        // it disappear again. Hooks are disabled so global hooks
        // never run inside fixtures.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-fetch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let origin = root.appendingPathComponent("origin.git")
        let seed = root.appendingPathComponent("seed")
        let clone = root.appendingPathComponent("clone")
        try git(root, ["init", "-q", "--bare", "-b", "main", origin.lastPathComponent])
        try git(root, ["init", "-q", "-b", "main", seed.lastPathComponent])
        try git(seed, ["config", "user.name", "Adby Tests"])
        try git(seed, ["config", "user.email", "adby@example.invalid"])
        try git(seed, ["commit", "-q", "--allow-empty", "-m", "base"])
        try git(seed, ["remote", "add", "origin", origin.path])
        try git(seed, ["-c", "core.hooksPath=/dev/null", "push", "-q", "origin", "main"])
        try git(root, ["-c", "core.hooksPath=/dev/null", "clone", "-q", origin.path, clone.lastPathComponent])

        let branch = "release/1.10.0"
        try git(seed, ["branch", branch])
        try git(seed, ["-c", "core.hooksPath=/dev/null", "push", "-q", "origin", branch])
        XCTAssertFalse(try GitWorktrees.branches(repository: clone.path)
            .contains { $0.name == "origin/\(branch)" })
        try GitWorktrees.fetch(repository: clone.path)
        XCTAssertTrue(try GitWorktrees.branches(repository: clone.path)
            .contains { $0.name == "origin/\(branch)" })

        try git(seed, ["-c", "core.hooksPath=/dev/null", "push", "-q", "origin", "--delete", branch])
        try GitWorktrees.fetch(repository: clone.path)
        XCTAssertFalse(try GitWorktrees.branches(repository: clone.path)
            .contains { $0.name == "origin/\(branch)" })
    }

    func testFetchWithoutRemoteIsNoOpAndBrokenRemoteThrows() throws {
        let plain = try repository()
        XCTAssertNoThrow(try GitWorktrees.fetch(repository: plain.path))

        let broken = try repository()
        try git(broken, ["remote", "add", "origin", "/no/such/repository"])
        XCTAssertThrowsError(try GitWorktrees.fetch(repository: broken.path))
    }

    func testBranchParsingKeepsMissingUpstreamAndOwner() {
        let text = "main\u{0}abc1234\u{0}origin/main\u{0}1700000000\n"
            + "solo\u{0}def5678\u{0}\u{0}1700000001\n"
        let parsed = GitWorktrees.parseBranches(text, owners: ["main": "/repo/main"], isRemote: false)
        XCTAssertEqual(parsed.map(\.name), ["main", "solo"])
        XCTAssertEqual(parsed[0].upstream, "origin/main")
        XCTAssertNil(parsed[1].upstream)
        XCTAssertEqual(parsed[0].worktreePath, "/repo/main")
        XCTAssertNil(parsed[1].worktreePath)
        XCTAssertNil(parsed[0].subject)
    }

    func testBranchParsingReadsCommitSubject() {
        let text = "release/2.95.0\u{0}abc1234\u{0}origin/release/2.95.0\u{0}1700000000\u{0}Fix login crash\n"
            + "main\u{0}def5678\u{0}\u{0}1700000001\u{0}\n"
        let parsed = GitWorktrees.parseBranches(text, owners: [:], isRemote: false)
        XCTAssertEqual(parsed[0].subject, "Fix login crash")
        XCTAssertNil(parsed[1].subject)
    }

    func testCommitSubjectReadsLatestTitleAndRejectsMissingRevision() throws {
        let root = try repository()
        XCTAssertEqual(GitWorktrees.commitSubject(repository: root.path, revision: "HEAD"), "fixture")
        XCTAssertNil(GitWorktrees.commitSubject(repository: root.path, revision: "no-such-revision"))
    }

    func testInvalidBranchExistingPathAndNonManagedRemovalAreRejected() throws {
        let root = try repository()
        let path = GitWorktrees.proposedPath(repository: root.path, branch: "adby/invalid-" + UUID().uuidString.prefix(8))
        XCTAssertThrowsError(try GitWorktrees.add(repository: root.path, path: path,
                                                 branch: "bad..branch", base: "HEAD", createBranch: true))
        XCTAssertThrowsError(try GitWorktrees.add(repository: root.path, path: root.path,
                                                 branch: "fixture", base: "HEAD", createBranch: false))
        XCTAssertThrowsError(try GitWorktrees.add(repository: root.path,
                                                 path: GitWorktrees.proposedPath(repository: root.path, branch: "missing"),
                                                 branch: "does-not-exist", base: "HEAD", createBranch: false))
        XCTAssertThrowsError(try GitWorktrees.remove(repository: root.path, path: root.path))
    }

    func testRepositoryRootAndExplicitInitialization() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-init-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(GitWorktrees.repositoryRoot(for: root.path))

        let initialized = try GitWorktrees.initialize(at: root.path)
        XCTAssertEqual(GitWorktrees.canonical(initialized), GitWorktrees.canonical(root.path))
        XCTAssertEqual(GitWorktrees.repositoryRoot(for: root.path),
                       GitWorktrees.canonical(root.path))

        let module = root.appendingPathComponent("Module")
        try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
        XCTAssertEqual(GitWorktrees.repositoryRoot(for: module.path),
                       GitWorktrees.canonical(root.path))
        // Initializing an existing repository returns the same root, never nests.
        XCTAssertEqual(GitWorktrees.canonical(try GitWorktrees.initialize(at: module.path)),
                       GitWorktrees.canonical(root.path))
    }

    func testPorcelainParsingHandlesDetachedLockedAndPrunable() {
        let text = """
        worktree /repo/main
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        worktree /repo/feature name
        HEAD 2222222222222222222222222222222222222222
        detached
        locked because of review

        worktree /repo/stale
        HEAD 3333333333333333333333333333333333333333
        branch refs/heads/stale
        prunable
        """
        let list = GitWorktrees.parsePorcelain(text, repository: "/repo/main")
        XCTAssertEqual(list.count, 3)
        XCTAssertTrue(list[0].isMain)
        XCTAssertEqual(list[0].branch, "main")
        XCTAssertEqual(list[1].path, "/repo/feature name")
        XCTAssertTrue(list[1].isDetached)
        XCTAssertTrue(list[1].isLocked)
        XCTAssertEqual(list[1].lockReason, "because of review")
        XCTAssertNil(list[1].branch)
        XCTAssertTrue(list[2].isPrunable)
    }

    func testLatestReleaseBranchPicksHighestVersionedRemoteRelease() {
        let branches = [
            GitBranch(name: "release/2.99.0", shortHash: "a"),
            GitBranch(name: "origin/master", shortHash: "b", isRemote: true),
            GitBranch(name: "origin/release/2.9", shortHash: "c", isRemote: true),
            GitBranch(name: "origin/release/2.10.0", shortHash: "d", isRemote: true),
            GitBranch(name: "origin/release/2.95.0", shortHash: "e", isRemote: true),
            GitBranch(name: "origin/feature-682821", shortHash: "f", isRemote: true),
        ]
        XCTAssertEqual(GitWorktrees.latestReleaseBranch(in: branches)?.name,
                        "origin/release/2.95.0")
    }

    func testLatestReleaseBranchComparesVersionsNumerically() {
        let branches = [
            GitBranch(name: "origin/release/2.9", shortHash: "a", isRemote: true),
            GitBranch(name: "origin/release/2.10", shortHash: "b", isRemote: true),
        ]
        XCTAssertEqual(GitWorktrees.latestReleaseBranch(in: branches)?.name,
                        "origin/release/2.10")
    }

    func testLatestReleaseBranchPrefersStrictShapeThenFresherCommit() {
        let shapes = [
            GitBranch(name: "origin/release_2.95.0", shortHash: "a", isRemote: true),
            GitBranch(name: "origin/release/2.95.0_test_integration", shortHash: "b", isRemote: true),
        ]
        XCTAssertEqual(GitWorktrees.latestReleaseBranch(in: shapes)?.name,
                        "origin/release_2.95.0")

        let sameShape = [
            GitBranch(name: "upstream/release/2.95.0", shortHash: "c", isRemote: true),
            GitBranch(name: "origin/release/2.95.0", shortHash: "d", isRemote: true),
        ]
        XCTAssertEqual(GitWorktrees.latestReleaseBranch(in: sameShape)?.name,
                        "upstream/release/2.95.0")
    }

    func testLatestReleaseBranchIgnoresLocalsAndNonReleases() {
        let branches = [
            GitBranch(name: "release/3.0.0", shortHash: "a"),
            GitBranch(name: "origin/feature/home", shortHash: "b", isRemote: true),
            GitBranch(name: "origin/HEAD", shortHash: "c", isRemote: true),
            GitBranch(name: "origin/hotfix/2.95.1", shortHash: "d", isRemote: true),
        ]
        XCTAssertNil(GitWorktrees.latestReleaseBranch(in: branches))
        XCTAssertEqual(GitWorktrees.releaseVersion(in: "origin/release/2.95.0_test"), [2, 95, 0])
        XCTAssertNil(GitWorktrees.releaseVersion(in: "origin/master"))
        XCTAssertTrue(GitWorktrees.isStrictReleaseName("origin/release/2.95.0"))
        XCTAssertTrue(GitWorktrees.isStrictReleaseName("origin/release_2_95"))
        XCTAssertFalse(GitWorktrees.isStrictReleaseName("origin/release/2.95.0_test_integration"))
    }
}
#endif
