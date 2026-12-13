#if os(macOS)
import AppKit
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class LogcatTableLayoutTests: XCTestCase {
    func testExistingColumnTitlesRefreshAfterLanguageChange() {
        defer { Localization.shared.use(.english) }
        let coordinator = LogcatTableView.Coordinator()
        let table = NSTableView()
        Localization.shared.use(.english)
        coordinator.updateColumns(in: table)
        XCTAssertEqual(table.tableColumns.first?.title, "Date / Time")

        Localization.shared.use(.simplifiedChinese)
        coordinator.updateColumns(in: table)
        XCTAssertEqual(table.tableColumns.first?.title, L("Date / Time"))
        XCTAssertEqual(table.tableColumns.last?.title, L("Message"))

        Localization.shared.use(.english)
        coordinator.updateColumnTitles(in: table)
        XCTAssertEqual(table.tableColumns.first?.title, "Date / Time")
        XCTAssertEqual(table.tableColumns.last?.title, "Message")
    }

    func testCompactWrapFitsAvailableWidthAndResizes() {
        let coordinator = LogcatTableView.Coordinator()
        coordinator.format = .compact
        coordinator.columns = LogcatColumn.compactDefaults
        coordinator.softWrap = true
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 500))
        let table = NSTableView()
        table.intercellSpacing = NSSize(width: 8, height: 1)
        scroll.documentView = table
        coordinator.updateColumns(in: table)

        for viewportWidth: CGFloat in [560, 800, 480] {
            scroll.setFrameSize(NSSize(width: viewportWidth, height: 500))
            coordinator.fitWrappedMessage(in: table, scroll: scroll)
            let contentWidth = table.tableColumns.reduce(CGFloat.zero) { $0 + $1.width }
                + CGFloat(table.numberOfColumns) * table.intercellSpacing.width
            XCTAssertEqual(contentWidth, scroll.contentSize.width, accuracy: 0.5)
            XCTAssertEqual(table.frame.width, scroll.contentSize.width, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(table.tableColumns.last!.width, 120)
        }
    }

    func testWrapKeepsReadableMinimumAndNoWrapKeepsHorizontalWidth() {
        let coordinator = LogcatTableView.Coordinator()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 560, height: 500))
        let table = NSTableView()
        scroll.documentView = table
        coordinator.softWrap = true
        coordinator.updateColumns(in: table)
        coordinator.fitWrappedMessage(in: table, scroll: scroll)
        XCTAssertEqual(table.tableColumns.last!.width, 120, accuracy: 0.5)
        XCTAssertGreaterThan(table.frame.width, scroll.contentSize.width)

        coordinator.softWrap = false
        coordinator.updateColumns(in: table)
        coordinator.fitWrappedMessage(in: table, scroll: scroll)
        XCTAssertEqual(table.tableColumns.last!.width, 1_200, accuracy: 0.5)
    }
}
#endif
