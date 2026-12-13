#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class BuildContextTests: XCTestCase {
    private func run(_ root: URL, _ arguments: [String]) -> Int32 {
        CommandRunner.run("/usr/bin/git", ["-C", root.path] + arguments,
                          environment: ProcessInfo.processInfo.environment, timeout: 20).0
    }

    private func repository() throws -> URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("adby-build-" + UUID().uuidString)
        let root = base.appendingPathComponent("ExampleProject")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Module"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        XCTAssertEqual(run(root, ["init", "-q"]), 0)
        XCTAssertEqual(run(root, ["config", "user.email", "test@example.com"]), 0)
        XCTAssertEqual(run(root, ["config", "user.name", "Adby Tests"]), 0)
        try "module\n".write(to: root.appendingPathComponent("Module/README.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(run(root, ["add", "."]), 0)
        XCTAssertEqual(run(root, ["commit", "-q", "-m", "fixture"]), 0)
        return root
    }

    func testPrimaryCheckoutKeepsModuleDirectoryAndRepositoryRoot() throws {
        let root = try repository()
        let module = root.appendingPathComponent("Module")
        let suite = "adby-build-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(module.path, forKey: "adby.projectPath")
        let model = AdbyModel(defaults: defaults, monitorsDevices: false)
        defer { model.shutdown() }
        let location = model.buildLocation(for: CheckoutContext(path: module.path, kind: .primary,
                                                                branch: "main", head: nil, managed: false))
        XCTAssertEqual(GitWorktrees.canonical(location.directory), GitWorktrees.canonical(module.path))
        XCTAssertEqual(GitWorktrees.canonical(location.root), GitWorktrees.canonical(root.path))
        XCTAssertFalse(location.isWorktree)
        XCTAssertFalse(location.missingModule)
    }

    func testLinkedWorktreeMapsTheSameModuleDirectory() throws {
        let root = try repository()
        let module = root.appendingPathComponent("Module")
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("adby-worktree-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: destination) }
        let worktree = try GitWorktrees.add(repository: root.path, path: destination.path,
                                            branch: "feature/context", base: "HEAD", createBranch: true)
        let suite = "adby-build-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(module.path, forKey: "adby.projectPath")
        let model = AdbyModel(defaults: defaults, monitorsDevices: false)
        defer { model.shutdown() }
        let context = CheckoutContext(path: worktree.path, kind: .linked, branch: "feature/context",
                                      head: worktree.head, managed: false)
        let location = model.buildLocation(for: context)
        XCTAssertEqual(GitWorktrees.canonical(location.root), GitWorktrees.canonical(worktree.path))
        XCTAssertEqual(GitWorktrees.canonical(location.directory),
                       GitWorktrees.canonical(worktree.path + "/Module"))
        XCTAssertTrue(location.isWorktree)
        XCTAssertFalse(location.missingModule)

        try FileManager.default.removeItem(atPath: worktree.path + "/Module")
        let fallback = model.buildLocation(for: context)
        XCTAssertEqual(GitWorktrees.canonical(fallback.directory), GitWorktrees.canonical(worktree.path))
        XCTAssertTrue(fallback.missingModule)
    }

    func testTaskRunsInTheSnapshotWorktreeAndKeepsItsTarget() async throws {
        let root = try repository()
        let module = root.appendingPathComponent("Module")
        try """
        {"package":"","actions":[{"id":"probe","title":"Probe","command":"pwd > adby-build-probe.txt","confirm":false,"requiresDevice":false}],"sourceRoots":[]}
        """.write(to: module.appendingPathComponent(".adby.json"), atomically: true, encoding: .utf8)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("adby-worktree-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: destination) }
        let worktree = try GitWorktrees.add(repository: root.path, path: destination.path,
                                            branch: "feature/task", base: "HEAD", createBranch: true)
        let suite = "adby-build-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(module.path, forKey: "adby.projectPath")
        let model = AdbyModel(defaults: defaults, monitorsDevices: false)
        defer { model.shutdown() }
        let context = CheckoutContext(path: worktree.path, kind: .linked, branch: "feature/task",
                                      head: worktree.head, managed: false)
        let action = try XCTUnwrap(model.config.actions.first { $0.id == "probe" })
        model.runAction(action, in: context)
        let started = try XCTUnwrap(model.activeTask)
        XCTAssertEqual(GitWorktrees.canonical(started.root), GitWorktrees.canonical(worktree.path))
        XCTAssertEqual(GitWorktrees.canonical(started.directory),
                       GitWorktrees.canonical(worktree.path + "/Module"))
        XCTAssertEqual(started.branch, "feature/task")
        for _ in 0..<400 where model.runningActionID != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let result = try XCTUnwrap(model.lastTaskResult)
        XCTAssertTrue(result.succeeded, result.exitDescription)
        let output = try String(contentsOfFile: worktree.path + "/Module/adby-build-probe.txt", encoding: .utf8)
        XCTAssertEqual(GitWorktrees.canonical(output.trimmingCharacters(in: .whitespacesAndNewlines)),
                       GitWorktrees.canonical(worktree.path + "/Module"))
    }

    func testNoCheckoutUsesTheToolbarProject() throws {
        let root = try repository()
        let suite = "adby-build-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(root.path, forKey: "adby.projectPath")
        let model = AdbyModel(defaults: defaults, monitorsDevices: false)
        defer { model.shutdown() }
        let location = model.buildLocation(for: nil)
        XCTAssertEqual(GitWorktrees.canonical(location.directory), GitWorktrees.canonical(root.path))
        XCTAssertEqual(GitWorktrees.canonical(location.root), GitWorktrees.canonical(root.path))
    }
}
#endif
