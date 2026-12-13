import XCTest
@testable import AdbyCore

final class SnapshotDiffTests: XCTestCase {
    private func node(resourceID: String, text: String = "", bounds: PageInspection.Rect? = .init(x: 0, y: 0, width: 40, height: 20),
                      hidden: Bool = false, className: String = "android.widget.TextView",
                      children: [PageInspection.Node] = []) -> PageInspection.Node {
        let node = PageInspection.Node(id: 0, className: className, resourceID: resourceID, text: text,
                                        contentDescription: "", bounds: bounds, hidden: hidden, depth: 0)
        for child in children { node.add(child) }
        return node
    }

    private func snapshot(_ roots: [PageInspection.Node], title: String = "HomeActivity",
                          type: String = "APPLICATION") -> PageInspection.Snapshot {
        PageInspection.Snapshot(windows: [PageInspection.Window(id: 0, title: title, type: type, layer: 0, roots: roots)])
    }

    func testIdenticalCapturesProduceNoChanges() {
        let make = { self.snapshot([self.node(resourceID: "com.app:id/title", text: "Settings")]) }
        let result = SnapshotDiff.compare(make(), make())
        XCTAssertTrue(result.isIdentical)
        XCTAssertEqual(result.changes, [])
        XCTAssertEqual(result.summary, L("No changes since the previous capture"))
    }

    func testAddedAndRemovedNodes() {
        let before = snapshot([node(resourceID: "com.app:id/a"), node(resourceID: "com.app:id/gone")])
        let after = snapshot([node(resourceID: "com.app:id/a"), node(resourceID: "com.app:id/new")])
        let result = SnapshotDiff.compare(before, after)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.removed, 1)
        XCTAssertEqual(result.changes.first(where: { $0.kind == .added })?.key, "id:new")
        XCTAssertEqual(result.changes.first(where: { $0.kind == .removed })?.key, "id:gone")
    }

    func testMovementBelowThresholdIsIgnoredAndAboveIsReported() {
        let before = snapshot([node(resourceID: "com.app:id/a", bounds: .init(x: 10, y: 10, width: 40, height: 20))])
        let nudged = snapshot([node(resourceID: "com.app:id/a", bounds: .init(x: 11, y: 12, width: 40, height: 20))])
        XCTAssertTrue(SnapshotDiff.compare(before, nudged).isIdentical, "2px noise must not report a move")

        let moved = snapshot([node(resourceID: "com.app:id/a", bounds: .init(x: 30, y: 10, width: 40, height: 20))])
        let result = SnapshotDiff.compare(before, moved)
        XCTAssertEqual(result.moved, 1)
        XCTAssertEqual(result.resized, 0)
        XCTAssertEqual(result.changes.first?.detail, "(10,10) → (30,10) px")
    }

    func testResizeAndMoveAreReportedSeparately() {
        let before = snapshot([node(resourceID: "com.app:id/a", bounds: .init(x: 0, y: 0, width: 100, height: 40))])
        let after = snapshot([node(resourceID: "com.app:id/a", bounds: .init(x: 12, y: 0, width: 140, height: 40))])
        let result = SnapshotDiff.compare(before, after)
        XCTAssertEqual(result.moved, 1)
        XCTAssertEqual(result.resized, 1)
        XCTAssertEqual(result.changes.first(where: { $0.kind == .resized })?.detail, "100×40 → 140×40 px")
    }

    func testTextChangeCanBeSuppressedOrKeyIgnored() {
        let before = snapshot([node(resourceID: "com.app:id/clock", text: "12:00")])
        let after = snapshot([node(resourceID: "com.app:id/clock", text: "12:01")])
        XCTAssertEqual(SnapshotDiff.compare(before, after).textChanged, 1)
        XCTAssertTrue(SnapshotDiff.compare(before, after, options: .init(compareText: false)).isIdentical)
        XCTAssertTrue(SnapshotDiff.compare(before, after,
                                           options: .init(ignoredKeyPrefixes: ["id:"])).isIdentical)
    }

    func testHiddenNodesAreIgnoredUnlessRequested() {
        let before = snapshot([node(resourceID: "com.app:id/a")])
        let after = snapshot([node(resourceID: "com.app:id/a"),
                              node(resourceID: "com.app:id/b", bounds: .init(x: 0, y: 0, width: 0, height: 0), hidden: true)])
        XCTAssertTrue(SnapshotDiff.compare(before, after).isIdentical)
        XCTAssertEqual(SnapshotDiff.compare(before, after, options: .init(includeHidden: true)).added, 1)
    }

    func testVisibilityChangeIsReported() {
        let before = snapshot([node(resourceID: "com.app:id/banner", bounds: .init(x: 0, y: 0, width: 10, height: 10))])
        let after = snapshot([node(resourceID: "com.app:id/banner", bounds: .init(x: 0, y: 0, width: 10, height: 10), hidden: true)])
        let result = SnapshotDiff.compare(before, after, options: .init(includeHidden: true))
        XCTAssertEqual(result.visibilityChanged, 1)
        XCTAssertEqual(result.changes.first(where: { $0.kind == .visibilityChanged })?.detail, L("Now hidden"))
    }

    func testWindowsAreMatchedSeparately() {
        let main = PageInspection.Window(id: 0, title: "MainActivity", type: "APPLICATION", layer: 0,
                                         roots: [node(resourceID: "com.app:id/title", text: "Main")])
        let dialog = PageInspection.Window(id: 1, title: "Dialog", type: "APPLICATION", layer: 1,
                                           roots: [node(resourceID: "com.app:id/title", text: "Confirm")])
        let before = PageInspection.Snapshot(windows: [main, dialog])
        let after = PageInspection.Snapshot(windows: [
            PageInspection.Window(id: 0, title: "MainActivity", type: "APPLICATION", layer: 0,
                                  roots: [node(resourceID: "com.app:id/title", text: "Main")]),
            PageInspection.Window(id: 1, title: "Dialog", type: "APPLICATION", layer: 1,
                                  roots: [node(resourceID: "com.app:id/title", text: "Cancel")]),
        ])
        let result = SnapshotDiff.compare(before, after)
        XCTAssertEqual(result.textChanged, 1, "Only the dialog text changed")
        XCTAssertEqual(result.changes.first?.window, "APPLICATION|Dialog")
    }

    func testDuplicateWindowsAndDuplicateKeysStayDistinct() {
        let first = PageInspection.Window(id: 0, title: "Popup", type: "APPLICATION", layer: 0,
                                          roots: [node(resourceID: "com.app:id/title", text: "One")])
        let second = PageInspection.Window(id: 1, title: "Popup", type: "APPLICATION", layer: 1,
                                           roots: [node(resourceID: "com.app:id/title", text: "Two")])
        let snapshot = PageInspection.Snapshot(windows: [first, second])
        let result = SnapshotDiff.compare(snapshot, snapshot)
        XCTAssertTrue(result.isIdentical)
    }

    func testResultOrderIsDeterministic() {
        let before = snapshot([node(resourceID: "com.app:id/a", text: "old"), node(resourceID: "com.app:id/b")])
        let after = snapshot([node(resourceID: "com.app:id/a", text: "new"), node(resourceID: "com.app:id/c")])
        let first = SnapshotDiff.compare(before, after)
        let second = SnapshotDiff.compare(before, after)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.changes.map(\.kind), [.textChanged, .added, .removed],
                       "Modifications and additions follow the new tree, removals follow the old tree")
    }
}
