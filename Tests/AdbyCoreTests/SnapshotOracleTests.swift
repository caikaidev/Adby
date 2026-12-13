import XCTest
@testable import AdbyCore

final class SnapshotOracleTests: XCTestCase {
    private func node(className: String = "android.widget.TextView", resourceID: String = "",
                      text: String = "", contentDescription: String = "", sourceTag: String = "",
                      bounds: PageInspection.Rect? = PageInspection.Rect(x: 0, y: 0, width: 10, height: 10),
                      hidden: Bool = false, children: [PageInspection.Node] = []) -> PageInspection.Node {
        let node = PageInspection.Node(id: 0, className: className, resourceID: resourceID, text: text,
                                        contentDescription: contentDescription, bounds: bounds,
                                        hidden: hidden, depth: 0)
        for child in children { node.add(child) }
        return node
    }

    private func snapshot(captureID: String = "capture-a", capturedAt: Date = Date(),
                          backend: String = "JDWP View tree") -> PageInspection.Snapshot {
        let duplicate1 = node(className: "android.widget.TextView", resourceID: "com.app:id/tv_title", text: "Same")
        let duplicate2 = node(className: "android.widget.TextView", resourceID: "com.app:id/tv_title", text: "Same")
        let hidden = node(resourceID: "com.app:id/spacer",
                          bounds: PageInspection.Rect(x: 0, y: 20, width: 0, height: 0), hidden: true)
        let inner = node(className: "android.widget.LinearLayout", bounds: PageInspection.Rect(x: 0, y: 20, width: 100, height: 40),
                         children: [
                            node(resourceID: "com.app:id/tv_subtitle", text: "你好\nname"),
                            duplicate1, duplicate2, hidden,
                         ])
        let root = node(className: "android.widget.FrameLayout", resourceID: "com.app:id/root",
                        bounds: PageInspection.Rect(x: 0, y: 0, width: 100, height: 100), children: [inner])
        let window = PageInspection.Window(id: 0, title: "HomeActivity", type: "APPLICATION", layer: 0, roots: [root])
        return PageInspection.Snapshot(windows: [window], boundsKind: .layout, boundsCompleteness: .full,
                                        pageKind: .xml, backend: backend, captureID: captureID,
                                        capturedAt: capturedAt,
                                        coordinateSpace: PageInspection.CoordinateSpace(width: 1080, height: 1920,
                                                                                       density: 420, fontScale: 1.0),
                                        captureStability: .stable)
    }

    private func decoded(_ snapshot: PageInspection.Snapshot) throws -> SnapshotOracle.Document {
        try JSONDecoder().decode(SnapshotOracle.Document.self, from: try SnapshotOracle.encode(snapshot))
    }

    func testEncodingIgnoresCaptureMetadataAndIsByteStable() throws {
        let first = try SnapshotOracle.encode(snapshot(captureID: "one", capturedAt: Date(timeIntervalSince1970: 1)))
        let second = try SnapshotOracle.encode(snapshot(captureID: "two", capturedAt: Date(timeIntervalSince1970: 999999)))
        XCTAssertEqual(first, second, "Capture ids and dates must not leak into the oracle")
        XCTAssertEqual(try SnapshotOracle.encode(snapshot()), first)
    }

    func testKeysPreferIdentityAndSuffixDuplicates() throws {
        let document = try decoded(snapshot())
        let nodes = try XCTUnwrap(document.windows.first).nodes
        XCTAssertEqual(nodes.map(\.key), [
            "id:root", "class:LinearLayout@0.0", "id:tv_subtitle",
            "id:tv_title", "id:tv_title~2", "id:spacer",
        ])
        XCTAssertEqual(nodes.map(\.path), ["0", "0.0", "0.0.0", "0.0.1", "0.0.2", "0.0.3"])
        XCTAssertEqual(nodes.map(\.depth), [0, 1, 2, 2, 2, 2])
    }

    func testHiddenAndZeroSizeNodesAreReportedButNotVisible() throws {
        let document = try decoded(snapshot())
        let nodes = try XCTUnwrap(document.windows.first).nodes
        let spacer = try XCTUnwrap(nodes.first { $0.resourceID == "com.app:id/spacer" })
        XCTAssertTrue(spacer.hidden)
        XCTAssertFalse(spacer.visible)
        XCTAssertEqual(document.capture.visibleNodeCount, document.capture.nodeCount - 1)
    }

    func testBoundsTextAndCoordinateSpaceRoundTrip() throws {
        let document = try decoded(snapshot())
        let subtitle = try XCTUnwrap(document.windows.first?.nodes.first { $0.resourceID == "com.app:id/tv_subtitle" })
        XCTAssertEqual(subtitle.text, "你好\nname")
        XCTAssertEqual(subtitle.bounds, PageInspection.Rect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertEqual(document.capture.coordinateSpace?.density, 420)
        XCTAssertEqual(document.capture.pageKind, "xml")
        XCTAssertEqual(document.capture.boundsKind, "layout")
        XCTAssertEqual(document.schemaVersion, SnapshotOracle.schemaVersion)
        XCTAssertEqual(document.capture.windowCount, 1)
    }

    func testDocumentIsStableWhenNodesOnlyMoveWithinTheSameParent() throws {
        let a = node(resourceID: "com.app:id/first")
        let b = node(resourceID: "com.app:id/second")
        let forward = node(className: "android.widget.LinearLayout", children: [a, b])
        let reversed = node(className: "android.widget.LinearLayout", children: [b, a])
        func keys(_ node: PageInspection.Node) throws -> [String] {
            let window = PageInspection.Window(id: 0, title: "T", type: "APPLICATION", layer: 0, roots: [node])
            let document = try JSONDecoder().decode(SnapshotOracle.Document.self,
                from: try SnapshotOracle.encode(PageInspection.Snapshot(windows: [window])))
            return document.windows[0].nodes.map { "\($0.key)@\($0.path)" }
        }
        XCTAssertNotEqual(try keys(forward), try keys(reversed), "Paths must reflect tree order")
        let baseKeys = try keys(forward).map { String($0.split(separator: "@").first!) }
        XCTAssertEqual(baseKeys, ["class:LinearLayout", "id:first", "id:second"],
                       "Identity must not depend on sibling order")
    }

    func testSidecarFileNameIsPerPage() {
        XCTAssertEqual(SnapshotOracle.fileName(for: "page-1"), "page-1.tree.json")
    }

    func testEmptySnapshotIsStillEncodable() throws {
        let document = try decoded(PageInspection.Snapshot(windows: []))
        XCTAssertEqual(document.windows.count, 0)
        XCTAssertEqual(document.capture.nodeCount, 0)
    }
}
