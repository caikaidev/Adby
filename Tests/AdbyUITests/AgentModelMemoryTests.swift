#if os(macOS)
import XCTest
@testable import Adby

/// The in-app model pick memory: `session/new` otherwise falls back to the
/// agent's platform default, so fresh chats must start at the last choice.
final class AgentModelMemoryTests: XCTestCase {
    private func makeMemory() throws -> (memory: AgentModelMemory, defaults: UserDefaults) {
        let suite = "AgentModelMemoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return (AgentModelMemory(defaults: defaults), defaults)
    }

    func testRemembersPerAgentAndTheNewestPickWins() throws {
        let (memory, _) = try makeMemory()
        XCTAssertNil(memory.last(for: "/agent/a"))
        memory.save("example-provider/model-a", for: "/agent/a")
        memory.save("example-provider/model-b", for: "/agent/b")
        XCTAssertEqual(memory.last(for: "/agent/a"), "example-provider/model-a")
        XCTAssertEqual(memory.last(for: "/agent/b"), "example-provider/model-b")
        XCTAssertNil(memory.last(for: "/agent/c"))
        XCTAssertNil(memory.last(for: ""))

        memory.save("example-provider/model-b", for: "/agent/a")
        XCTAssertEqual(memory.last(for: "/agent/a"), "example-provider/model-b")
    }

    func testIgnoresBlankModelsAndBoundsTheAgents() throws {
        let (memory, _) = try makeMemory()
        memory.save("   ", for: "/agent/a")
        XCTAssertNil(memory.last(for: "/agent/a"), "a blank pick is not a choice")

        for index in 0..<(AgentModelMemory.capacity + 2) {
            memory.save("model-\(index)", for: "/agent/\(index)")
        }
        XCTAssertNil(memory.last(for: "/agent/0"), "the oldest agents fall off")
        XCTAssertEqual(
            memory.last(for: "/agent/\(AgentModelMemory.capacity + 1)"),
            "model-\(AgentModelMemory.capacity + 1)"
        )
    }
}
#endif
