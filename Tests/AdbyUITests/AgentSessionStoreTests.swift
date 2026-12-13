#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

/// The per-checkout conversation registry: entry identity, session reuse, the
/// cap, closing, project-change cleanup and the completion forwarding the
/// review loop relies on. `startSessionHandler` replaces the real agent spawn.
@MainActor
final class AgentSessionStoreTests: XCTestCase {
    private func makeStore() throws -> (store: AgentSessionStore, primary: ACPConnectionModel,
                                        defaults: UserDefaults, started: RecordingHandler) {
        let suite = "AgentSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let primary = ACPConnectionModel(defaults: defaults)
        let store = AgentSessionStore(defaults: defaults)
        let started = RecordingHandler()
        store.startSessionHandler = { _, path in started.paths.append(path) }
        store.bind(primary: primary)
        return (store, primary, defaults, started)
    }

    /// Records the checkouts handed to startSessionHandler.
    @MainActor final class RecordingHandler {
        var paths: [String] = []
    }

    private func canonical(_ path: String) throws -> String {
        try XCTUnwrap(GitWorktrees.canonical(path))
    }

    private func path(_ name: String) -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-store-" + UUID().uuidString + "-" + name).path
    }

    /// The primary conversation is registered by the main project, selected,
    /// and always the shared model — never duplicated.
    func testPrimaryEntryFollowsTheMainProject() throws {
        let (store, primary, _, _) = try makeStore()
        let project = path("project")
        let canonicalProject = try canonical(project)

        store.mainProjectDidChange(project)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.checkoutPath, canonicalProject)
        XCTAssertEqual(store.entries.first?.isPrimary, true)
        XCTAssertTrue(store.selectedModel === primary, "the primary entry's model is the shared session")
        XCTAssertEqual(store.selectedID, canonicalProject)

        // The shared model is returned for the project path without an entry.
        XCTAssertTrue(store.session(for: project) === primary)
        XCTAssertEqual(store.entries.count, 1, "the project path never creates a worktree entry")

        // A different project moves the primary entry and keeps selection.
        let other = path("other")
        store.mainProjectDidChange(other)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.checkoutPath, try canonical(other))
        XCTAssertEqual(store.selectedID, try canonical(other))
    }

    /// An empty project clears every entry; the shared conversation still
    /// answers as the pane's fallback until a project returns.
    func testEmptyProjectClearsEntries() throws {
        let (store, primary, _, _) = try makeStore()
        store.mainProjectDidChange(path("project"))
        let worktree = path("worktree")
        XCTAssertNotNil(store.session(for: worktree))
        XCTAssertEqual(store.entries.count, 2)

        store.mainProjectDidChange("")
        XCTAssertEqual(store.entries.count, 0)
        XCTAssertNil(store.selectedID)
        XCTAssertTrue(store.selectedModel === primary,
                      "with no entry the pane falls back to the shared conversation")
    }

    /// A worktree checkout gets its own conversation, reused on the next ask.
    func testWorktreeSessionIsCreatedOnceAndSelected() throws {
        let (store, primary, _, started) = try makeStore()
        store.mainProjectDidChange(path("project"))
        let worktree = path("worktree")

        let first = try XCTUnwrap(store.session(for: worktree))
        XCTAssertFalse(first === primary, "a worktree gets its own conversation model")
        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.selectedID, try canonical(worktree), "opening selects the new session")
        XCTAssertTrue(store.selectedModel === first)
        XCTAssertEqual(started.paths, [try canonical(worktree)],
                       "the new model is started in its checkout")

        let second = try XCTUnwrap(store.session(for: worktree + "/"))
        XCTAssertTrue(second === first, "the same checkout reuses its conversation")
        XCTAssertEqual(started.paths.count, 1, "reuse never starts a second session")

        // create: false only looks up; it never spawns an entry.
        XCTAssertNil(store.session(for: path("unknown"), create: false))
    }

    /// The total entry count (primary included) is capped by maximumSessions.
    func testSessionCapRefusesFurtherWorktreeEntries() throws {
        let (store, _, defaults, _) = try makeStore()
        store.mainProjectDidChange(path("project"))
        store.maximumSessions = 2
        XCTAssertEqual(defaults.integer(forKey: AgentSessionStore.maximumSessionsKey), 2,
                       "the cap persists")

        XCTAssertNotNil(store.session(for: path("one")))
        XCTAssertNil(store.session(for: path("two")), "the cap counts the primary entry too")
        XCTAssertEqual(store.entries.count, 2)
    }

    /// Closing removes the worktree conversation and falls back to the
    /// primary; the primary itself can only be selected, never closed.
    func testCloseRemovesWorktreeEntryOnly() throws {
        let (store, primary, _, _) = try makeStore()
        let project = path("project")
        store.mainProjectDidChange(project)
        let worktree = path("worktree")
        XCTAssertNotNil(store.session(for: worktree))

        store.close(project)
        XCTAssertEqual(store.entries.count, 2, "closing the primary checkout is a no-op")

        store.close(worktree)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.selectedID, try canonical(project), "closing falls back to the primary")
        XCTAssertTrue(store.selectedModel === primary)
    }

    /// Only worktrees of the new project's repository survive a project
    /// switch; foreign worktree conversations are closed.
    func testProjectSwitchClosesForeignWorktreeSessions() throws {
        let (store, _, _, _) = try makeStore()
        let (repoA, worktreeA, repoB) = try fixtureRepositories()
        defer {
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: worktreeA)
            try? FileManager.default.removeItem(at: repoB)
        }

        store.mainProjectDidChange(repoA.path)
        XCTAssertNotNil(store.session(for: worktreeA.path))
        XCTAssertEqual(store.entries.count, 2)

        // Same repository: re-selecting the project keeps the worktree entry.
        store.mainProjectDidChange(repoA.path)
        XCTAssertEqual(store.entries.count, 2)

        // A different repository closes the foreign worktree conversation.
        store.mainProjectDidChange(repoB.path)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries.first?.checkoutPath, try canonical(repoB.path))
        XCTAssertNil(store.entry(for: worktreeA.path))
    }

    /// Every entry's settled prompt reaches onPromptCompleted with its model
    /// and checkout, which is how the review loop routes completions to the
    /// conversation the staged run belongs to.
    func testSettledPromptsAreForwardedWithTheirModel() throws {
        let (store, primary, _, _) = try makeStore()
        let project = path("project")
        store.mainProjectDidChange(project)
        let worktree = path("worktree")
        var forwarded: [(model: ACPConnectionModel, checkout: String?)] = []
        store.onPromptCompleted = { forwarded.append(($0, $1)) }

        primary.simulateCompletedPrompt()
        let worktreeModel = try XCTUnwrap(store.session(for: worktree))
        worktreeModel.simulateCompletedPrompt()

        XCTAssertEqual(forwarded.count, 2)
        XCTAssertTrue(forwarded[0].model === primary)
        XCTAssertEqual(forwarded[0].checkout, try canonical(project))
        XCTAssertTrue(forwarded[1].model === worktreeModel)
        XCTAssertEqual(forwarded[1].checkout, try canonical(worktree))

        // Closing stops forwarding that conversation's completions.
        store.close(worktree)
        forwarded.removeAll()
        primary.simulateCompletedPrompt()
        worktreeModel.simulateCompletedPrompt()
        XCTAssertEqual(forwarded.count, 1)
        XCTAssertTrue(forwarded[0].model === primary)
    }

    /// Two real git repositories: A carries a linked worktree, B is unrelated.
    private func fixtureRepositories() throws -> (repoA: URL, worktreeA: URL, repoB: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-store-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let repoA = base.appendingPathComponent("repo-a")
        let worktreeA = base.appendingPathComponent("worktree-a")
        let repoB = base.appendingPathComponent("repo-b")
        let git = { (repo: URL, args: [String]) throws in
            let result = CommandRunner.run("/usr/bin/git", ["-C", repo.path] + args,
                                           environment: ProcessInfo.processInfo.environment, timeout: 10)
            guard result.0 == 0 else { throw NSError(domain: "git", code: Int(result.0)) }
        }
        for repo in [repoA, repoB] {
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            try git(repo, ["init", "-q", "-b", "main"])
            try "one\n".write(to: repo.appendingPathComponent("Example.kt"),
                             atomically: true, encoding: .utf8)
            try git(repo, ["add", "."])
            try git(repo, ["-c", "user.email=adby@test", "-c", "user.name=Adby",
                          "commit", "-q", "-m", "fixture"])
        }
        try git(repoA, ["worktree", "add", "-q", "-b", "feature", worktreeA.path])
        return (repoA, worktreeA, repoB)
    }
}
#endif
