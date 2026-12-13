#if os(macOS)
import Foundation

/// The last model the user chose in the picker, per agent.
///
/// ACP has no "remember my last model": `session/new` asks the agent for its
/// default. This store covers the in-app pick so the next fresh chat starts
/// where the user left off. Keyed by the agent executable; bounded.
final class AgentModelMemory {
    static let defaultsKey = "adby.acp.lastModels"
    /// How many agents are remembered at once (newest first).
    static let capacity = 8

    struct Entry: Codable, Equatable {
        var agent: String
        var model: String
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func last(for agent: String) -> String? {
        guard !agent.isEmpty else { return nil }
        return entries().first { $0.agent == agent }?.model
    }

    func save(_ model: String, for agent: String) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !agent.isEmpty, !trimmed.isEmpty else { return }
        var all = entries().filter { $0.agent != agent }
        all.insert(Entry(agent: agent, model: trimmed), at: 0)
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
