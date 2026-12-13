#if os(macOS)
import Foundation
import AdbyAgentKit

/// The commands an agent advertised via `available_commands_update`.
///
/// The agent pushes that update only after `session/new`: resuming a chat
/// (`session/load`), reconnecting, or opening a fresh window stays silent, so
/// the composer's slash menu would be empty until a new session runs. Keeping
/// the last set per agent makes the menu usable immediately; any new session
/// refreshes it. Keyed by the agent executable (falling back to its name), so
/// switching agents never leaks another agent's commands.
final class ACPAgentCommandStore {
    static let defaultsKey = "adby.acp.agentCommands"
    /// How many agents are remembered at once (newest first).
    static let capacity = 6

    struct Entry: Codable, Equatable {
        struct Command: Codable, Equatable {
            var name: String
            var description: String
        }

        var agent: String
        var commands: [Command]
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func commands(for agent: String) -> [ACPAvailableCommand] {
        guard !agent.isEmpty else { return [] }
        let cached = entries().first { $0.agent == agent }?.commands ?? []
        return cached.map { ACPAvailableCommand(name: $0.name, description: $0.description) }
    }

    func save(_ commands: [ACPAvailableCommand], for agent: String) {
        guard !agent.isEmpty else { return }
        var all = entries().filter { $0.agent != agent }
        all.insert(
            Entry(
                agent: agent,
                commands: commands.map {
                    Entry.Command(name: $0.name, description: $0.description)
                }
            ),
            at: 0
        )
        if all.count > Self.capacity {
            all = Array(all.prefix(Self.capacity))
        }
        if let data = try? JSONEncoder().encode(all) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    private func entries() -> [Entry] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return []
        }
        return entries
    }
}
#endif
