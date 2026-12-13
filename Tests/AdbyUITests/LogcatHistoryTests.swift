#if os(macOS)
import XCTest
@testable import Adby

@MainActor
final class LogcatHistoryTests: XCTestCase {
    func testNamedFavoriteSurvivesReloadAndDeletion() throws {
        let suite = "LogcatHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LogcatHistoryStore(defaults: defaults)
        store.record("level:V name:AllCheck", name: "AllCheck")
        let id = try XCTUnwrap(store.items.first?.id)
        store.toggleFavorite(id)

        let restored = LogcatHistoryStore(defaults: defaults)
        XCTAssertEqual(restored.items, store.items)
        XCTAssertEqual(restored.items.first?.title, "AllCheck")
        XCTAssertEqual(restored.items.first?.query, "level:V name:AllCheck")
        XCTAssertEqual(restored.items.first?.isFavorite, true)
        restored.delete(id)
        XCTAssertTrue(LogcatHistoryStore(defaults: defaults).items.isEmpty)
    }

    func testHistoryDeduplicatesAndKeepsFavoritesBeforeRecentQueries() throws {
        let suite = "LogcatHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LogcatHistoryStore(defaults: defaults)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        store.record("tag:keep", at: start)
        let favoriteID = try XCTUnwrap(store.items.first?.id)
        store.toggleFavorite(favoriteID)
        for index in 0..<120 {
            store.record("pid:\(index)", at: start.addingTimeInterval(Double(index + 1)))
        }
        XCTAssertEqual(store.items.count, 100)
        XCTAssertEqual(store.sortedItems.first?.id, favoriteID)
        store.record(" pid:119 ", at: start.addingTimeInterval(200))
        XCTAssertEqual(store.items.count, 100)
        XCTAssertEqual(store.sortedItems[1].query, "pid:119")
        XCTAssertEqual(store.items.filter { $0.query == "pid:119" }.count, 1)
    }
}
#endif
