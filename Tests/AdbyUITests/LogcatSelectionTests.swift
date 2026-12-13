#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class LogcatSelectionTests: XCTestCase {
    private func entry(_ message: String, tag: String = "中文🙂Tag") -> LogcatEntry {
        LogcatEntry("2026-11-12 12:00:00.000 42 43 I \(tag): \(message)")
    }

    func testUTF16SelectionCopyReuseUpdateEvictionAndClear() throws {
        let coordinator = LogcatTableView.Coordinator()
        let first = entry("prefix 中文🙂\nsecond line")
        let second = entry("different")
        coordinator.entries = [first, second]
        let cell = LogcatSelectableTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        coordinator.configureSelectable(cell, entry: first, column: .message)
        let range = (first.message as NSString).range(of: "中文🙂\nsecond")
        cell.setSelectedRange(range)
        coordinator.captureSelection(cell)
        XCTAssertEqual(coordinator.textSelection?.text(in: coordinator.entries), "中文🙂\nsecond")
        let pasteboard = NSPasteboard.general
        cell.copy(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "中文🙂\nsecond")

        // Same physical cell, another log ID: never carry a native range over.
        coordinator.configureSelectable(cell, entry: second, column: .message)
        XCTAssertEqual(cell.selectedRange().length, 0)
        XCTAssertEqual(coordinator.textSelection?.entryID, first.id)
        coordinator.entries.append(entry("stream"))
        coordinator.reconcileTextSelection()
        coordinator.configureSelectable(cell, entry: first, column: .message)
        XCTAssertEqual(cell.selectedRange(), range)
        coordinator.entries.removeFirst()
        coordinator.reconcileTextSelection()
        XCTAssertNil(coordinator.textSelection)
        coordinator.entries = [second]
        coordinator.configureSelectable(cell, entry: second, column: .message)
        cell.setSelectedRange(NSRange(location: 0, length: 3))
        coordinator.captureSelection(cell)
        coordinator.entries = []
        coordinator.reconcileTextSelection()
        XCTAssertNil(coordinator.textSelection)
    }

    func testContextMenuPreservesSelectionAndScopesItToCell() throws {
        let coordinator = LogcatTableView.Coordinator()
        let first = entry("selected message"), second = entry("another message")
        coordinator.entries = [first, second]
        coordinator.textSelection = .init(entryID: first.id, field: .message, range: NSRange(location: 0, length: 8))
        let menu = NSMenu()
        coordinator.addSelectionActions(to: menu, entry: first, column: .message)
        XCTAssertEqual(menu.items.count, 4)
        let savedSelection = coordinator.textSelection
        var draft: LogcatRuleDraft?
        coordinator.onRule = { draft = $0 }
        let create = menu.items[2]
        _ = create.target?.perform(create.action!, with: create)
        XCTAssertEqual(draft?.condition.value, "selected")
        XCTAssertEqual(draft?.condition.operation, .contains)
        XCTAssertEqual(coordinator.textSelection, savedSelection)
        for (entry, column) in [(second, LogcatColumn.message), (first, .tag)] {
            let other = NSMenu()
            coordinator.addSelectionActions(to: other, entry: entry, column: column)
            XCTAssertTrue(other.items.isEmpty)
        }
        coordinator.textSelection = .init(entryID: first.id, field: .tag,
                                          range: NSRange(location: 0, length: (first.tag! as NSString).length))
        let tagMenu = NSMenu()
        coordinator.addSelectionActions(to: tagMenu, entry: first, column: .tag)
        let tagCreate = tagMenu.items[2]
        _ = tagCreate.target?.perform(tagCreate.action!, with: tagCreate)
        XCTAssertEqual(draft?.condition.operation, .equals)
    }

    func testCommandCopyDispatchAndPureColumnCopy() throws {
        let coordinator = LogcatTableView.Coordinator()
        let table = LogcatNativeTableView()
        coordinator.table = table
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.entries = [entry("first\nline"), entry("second", tag: "Other")]
        coordinator.updateColumns(in: table)
        table.reloadData()
        table.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
        XCTAssertEqual(coordinator.selectedValues(column: .message), ["first\nline", "second"])
        XCTAssertEqual(coordinator.selectedValues(column: .tag), ["中文🙂Tag", "Other"])
        table.copySelection = { coordinator.copySelectedRows() }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c",
            isARepeat: false, keyCode: 8))
        XCTAssertTrue(table.performKeyEquivalent(with: event))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), coordinator.entries.map(\.raw).joined(separator: "\n"))
        coordinator.textSelection = .init(entryID: coordinator.entries[0].id, field: .message, range: NSRange(location: 0, length: 5))
        XCTAssertTrue(table.performKeyEquivalent(with: event))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "first")
        let cell = LogcatSelectableTextView(frame: .zero)
        coordinator.configureSelectable(cell, entry: coordinator.entries[0], column: .message)
        XCTAssertTrue(cell.performKeyEquivalent(with: event))
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "first")
    }

    func testHighlightWrapAndFontSurviveSelection() throws {
        let coordinator = LogcatTableView.Coordinator()
        let entry = entry("中文🙂 matching\nsecond line")
        coordinator.entries = [entry]
        coordinator.highlight = try LogcatQuery.parse("message:matching").get()
        coordinator.softWrap = true
        coordinator.setFontSize(28)
        let cell = LogcatSelectableTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 200))
        coordinator.configureSelectable(cell, entry: entry, column: .message)
        XCTAssertEqual(cell.font?.pointSize, 28)
        XCTAssertEqual(cell.textContainer?.maximumNumberOfLines, 0)
        let hit = (entry.message as NSString).range(of: "matching")
        XCTAssertNotNil(cell.textStorage?.attribute(.backgroundColor, at: hit.location, effectiveRange: nil))
        cell.setSelectedRange(hit)
        coordinator.captureSelection(cell)
        coordinator.softWrap = false
        coordinator.setFontSize(9)
        coordinator.configureSelectable(cell, entry: entry, column: .message)
        XCTAssertEqual(cell.font?.pointSize, 9)
        XCTAssertEqual(cell.textContainer?.maximumNumberOfLines, 1)
        XCTAssertEqual(cell.selectedRange(), hit)
    }

    func testNativeVirtualizationAtFiftyThousandRows() throws {
        let coordinator = LogcatTableView.Coordinator()
        coordinator.entries = (0..<50_000).map { entry("synthetic \($0) 中文🙂") }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let table = LogcatNativeTableView()
        coordinator.table = table
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.updateColumns(in: table)
        scroll.documentView = table
        table.reloadData()
        scroll.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let range = NSRange(location: 0, length: 9)
        coordinator.textSelection = .init(entryID: coordinator.entries[0].id, field: .message, range: range)
        let start = Date()
        for index in 0..<4 {
            coordinator.entries.append(entry("tick \(index)"))
            coordinator.reconcileTextSelection()
            table.reloadData()
            scroll.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        var rowCount = 0
        table.enumerateAvailableRowViews { _, _ in rowCount += 1 }
        XCTAssertGreaterThan(rowCount, 0)
        XCTAssertLessThan(rowCount, 100)
        XCTAssertEqual(coordinator.textSelection?.text(in: coordinator.entries), "synthetic")
        print("Logcat 50k: four reload/layout cycles \(Date().timeIntervalSince(start))s; available rows \(rowCount)")
    }

    func testStreamingUpdateRestoresIDRangeAndDefersDuringDrag() throws {
        let coordinator = LogcatTableView.Coordinator()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        let table = LogcatNativeTableView()
        scroll.documentView = table
        coordinator.table = table
        table.delegate = coordinator
        table.dataSource = coordinator
        coordinator.updateColumns(in: table)
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let first = entry("first"), selected = entry("选中文🙂\nsecond"), last = entry("last")
        var following = true
        func update(_ entries: [LogcatEntry], size: Double = 12, wrap: Bool = true) {
            LogcatTableView(entries: entries, highlight: .empty, format: .standard,
                            columns: [.tag, .message], softWrap: wrap, fontSize: size, follow: following,
                            onFollowChange: { following = $0 }, onQuery: { _ in })
                .update(scroll, coordinator: coordinator)
            window.displayIfNeeded()
        }
        update([first, selected])
        let cell = try XCTUnwrap(table.view(atColumn: 1, row: 1, makeIfNecessary: true) as? LogcatSelectableTextView)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
        cell.onBeginSelection(event)
        XCTAssertFalse(following)
        cell.setSelectedRange((selected.message as NSString).range(of: "中文🙂"))
        coordinator.captureSelection(cell)
        update([first, selected, last])
        XCTAssertEqual(coordinator.entries.count, 2, "Do not recycle a cell while AppKit tracks its drag")
        cell.onEndSelection()
        XCTAssertEqual(coordinator.entries.count, 3)
        XCTAssertNil(coordinator.pendingUpdate)
        XCTAssertEqual(coordinator.textSelection?.text(in: coordinator.entries), "中文🙂")
        update([selected, last], size: 28)
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 0))
        let restored = try XCTUnwrap(table.view(atColumn: 1, row: 0, makeIfNecessary: true) as? LogcatSelectableTextView)
        XCTAssertEqual(restored.entryID, selected.id)
        XCTAssertEqual(restored.selectedRange(), (selected.message as NSString).range(of: "中文🙂"))
        XCTAssertEqual(restored.font?.pointSize, 28)
        update([selected, last], size: 9, wrap: false)
        XCTAssertEqual(coordinator.textSelection?.text(in: coordinator.entries), "中文🙂")
        update([last])
        XCTAssertNil(coordinator.textSelection)
        update([])
        XCTAssertEqual(table.numberOfRows, 0)
    }
}
#endif
