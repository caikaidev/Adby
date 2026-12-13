#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class LogcatFontSizeTests: XCTestCase {
    func testFontPreferencePersistsIndependently() throws {
        let suite = "LogcatFontSizeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = AppStorage(wrappedValue: LogcatPreferences.defaultFontSize,
                                    LogcatPreferences.fontSizeKey, store: defaults)
        XCTAssertEqual(preference.wrappedValue, 12)
        preference.wrappedValue = 20
        let restored = AppStorage(wrappedValue: LogcatPreferences.defaultFontSize,
                                  LogcatPreferences.fontSizeKey, store: defaults)
        XCTAssertEqual(restored.wrappedValue, 20)
        restored.wrappedValue = LogcatPreferences.defaultFontSize
        XCTAssertEqual(defaults.double(forKey: LogcatPreferences.fontSizeKey), 12)
        XCTAssertNil(defaults.object(forKey: "adby.terminal.fontSize"))
    }

    func testSupportedSizesUpdateAllCellsAndSingleLineHeight() throws {
        let coordinator = LogcatTableView.Coordinator()
        coordinator.entries = [
            LogcatEntry("2026-11-12 12:00:00.000 42 43 I Tag: message"),
            .systemEvent(.processStarted, processName: "com.example", pid: 42)
        ]
        let table = NSTableView()
        coordinator.updateColumns(in: table)
        for size in 9...28 {
            coordinator.setFontSize(Double(size))
            for row in coordinator.entries.indices {
                for column in table.tableColumns {
                    let cell = try XCTUnwrap(coordinator.tableView(table, viewFor: column, row: row))
                    let font = try XCTUnwrap((cell as? NSTextField)?.font ?? (cell as? NSTextView)?.font)
                    XCTAssertEqual(font.pointSize, CGFloat(size))
                    XCTAssertGreaterThanOrEqual(coordinator.tableView(table, heightOfRow: row),
                                                NSLayoutManager().defaultLineHeight(for: font))
                }
            }
        }
    }

    func testWrappedRowHeightIsRecomputedWhenFontChanges() {
        let coordinator = LogcatTableView.Coordinator()
        coordinator.softWrap = true
        coordinator.columns = [.message]
        coordinator.entries = [LogcatEntry("2026-11-12 12:00:00.000 42 43 I Tag: "
                                          + String(repeating: "长日志🙂 wrapping text ", count: 12))]
        let table = NSTableView()
        coordinator.updateColumns(in: table)
        table.tableColumns[0].width = 180
        let initial = coordinator.tableView(table, heightOfRow: 0)
        coordinator.setFontSize(28)
        XCTAssertGreaterThan(coordinator.tableView(table, heightOfRow: 0), initial)
        coordinator.setFontSize(12)
        XCTAssertEqual(coordinator.tableView(table, heightOfRow: 0), initial)
    }

    func testFontPreferenceBoundsAndInvalidValues() {
        XCTAssertEqual(LogcatPreferences.normalizedFontSize(0), 9)
        XCTAssertEqual(LogcatPreferences.normalizedFontSize(100), 28)
        XCTAssertEqual(LogcatPreferences.normalizedFontSize(.nan), 12)
        XCTAssertEqual(LogcatPreferences.normalizedFontSize(.infinity), 12)
    }
}
#endif
