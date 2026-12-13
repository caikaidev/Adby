#if os(macOS)
import XCTest
import AdbyAgentKit
@testable import Adby

/// The per-agent command cache: the agent only pushes
/// `available_commands_update` after `session/new`, so a resumed chat reads
/// the remembered set instead of an empty slash menu.
final class AgentCommandStoreTests: XCTestCase {
    private func makeStore() throws -> (store: ACPAgentCommandStore, defaults: UserDefaults) {
        let suite = "AgentCommandStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (ACPAgentCommandStore(defaults: defaults), defaults)
    }

    func testRemembersCommandsPerAgent() throws {
        let (store, _) = try makeStore()
        let commands = [
            ACPAvailableCommand(name: "init", description: "guided setup"),
            ACPAvailableCommand(name: "review", description: "review changes"),
        ]
        store.save(commands, for: "/opt/example-agent/bin/agent")
        store.save([ACPAvailableCommand(name: "other")], for: "/opt/agent")

        XCTAssertEqual(store.commands(for: "/opt/example-agent/bin/agent"), commands)
        XCTAssertEqual(store.commands(for: "/opt/agent"), [ACPAvailableCommand(name: "other")])
        XCTAssertEqual(store.commands(for: "/missing"), [], "unknown agents stay empty")
        XCTAssertEqual(store.commands(for: ""), [], "an empty key is ignored")
    }

    func testSavingAgainRefreshesInsteadOfDuplicating() throws {
        let (store, _) = try makeStore()
        let agent = "/opt/example-agent/bin/agent"
        store.save([ACPAvailableCommand(name: "old")], for: agent)
        store.save([ACPAvailableCommand(name: "new")], for: agent)
        XCTAssertEqual(store.commands(for: agent), [ACPAvailableCommand(name: "new")])
    }

    func testCapacityKeepsTheNewestAgents() throws {
        let (store, _) = try makeStore()
        for index in 0..<(ACPAgentCommandStore.capacity + 2) {
            store.save([ACPAvailableCommand(name: "cmd-\(index)")], for: "/agent/\(index)")
        }
        XCTAssertEqual(
            store.commands(for: "/agent/0"),
            [],
            "the oldest agents fall off the cache"
        )
        XCTAssertEqual(
            store.commands(for: "/agent/\(ACPAgentCommandStore.capacity + 1)"),
            [ACPAvailableCommand(name: "cmd-\(ACPAgentCommandStore.capacity + 1)")],
            "the newest survive"
        )
    }
}
#endif
