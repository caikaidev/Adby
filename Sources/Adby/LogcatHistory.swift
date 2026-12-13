#if os(macOS)
import Foundation
import SwiftUI
import AdbyCore

struct LogcatHistoryItem: Codable, Equatable, Identifiable {
    var id: UUID
    var query: String
    var name: String
    var isFavorite: Bool
    var lastUsedAt: Date

    var title: String { name.isEmpty ? query : name }
}

@MainActor
final class LogcatHistoryStore: ObservableObject {
    @Published private(set) var items: [LogcatHistoryItem] = []
    private let defaults: UserDefaults
    private let key = "adby.logcatQueryHistory"
    private let maximumItems = 100

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode([LogcatHistoryItem].self, from: data) else { return }
        items = saved
    }

    var sortedItems: [LogcatHistoryItem] {
        items.sorted {
            if $0.isFavorite != $1.isFavorite { return $0.isFavorite }
            return $0.lastUsedAt > $1.lastUsedAt
        }
    }

    func record(_ source: String, name: String = "", at date: Date = Date()) {
        let query = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        if let index = items.firstIndex(where: { $0.query == query }) {
            items[index].lastUsedAt = date
            if !name.isEmpty { items[index].name = name }
        } else {
            items.append(LogcatHistoryItem(id: UUID(), query: query, name: name,
                                           isFavorite: false, lastUsedAt: date))
        }
        trimIfNeeded()
        save()
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isFavorite.toggle()
        save()
    }

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    private func trimIfNeeded() {
        guard items.count > maximumItems else { return }
        let keep = Set(sortedItems.prefix(maximumItems).map(\.id))
        items.removeAll { !keep.contains($0.id) }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: key)
    }
}
#endif
