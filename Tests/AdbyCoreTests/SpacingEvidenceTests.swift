import XCTest
@testable import AdbyCore

final class SpacingEvidenceTests: XCTestCase {
    private func node(_ bounds: PageInspection.Rect?, properties: [String: String] = [:]) -> PageInspection.Node {
        PageInspection.Node(id: 0, className: "android.view.View", resourceID: "", text: "",
                            contentDescription: "", bounds: bounds, hidden: false, depth: 0, properties: properties)
    }

    private func insets(_ prefix: String, _ sides: [String], _ values: [Int]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: zip(sides, values).map { (prefix + $0, String($1)) })
    }

    func testParentPaddingAndChildMarginRemainSeparateFromMeasuredDistance() {
        let parent = node(.init(x: 100, y: 200, width: 200, height: 100),
                          properties: insets("padding:mPadding", ["Left", "Top", "Right", "Bottom"], [16, 0, 0, 0]))
        let child = node(.init(x: 124, y: 210, width: 50, height: 20),
                         properties: insets("layout:layout_", ["leftMargin", "topMargin", "rightMargin", "bottomMargin"], [8, 0, 0, 0]))
        parent.add(child)
        let evidence = PageInspection.SpacingEvidence(node: child)
        XCTAssertEqual(evidence.parentOffsets, .init(left: 24, top: 10, right: 126, bottom: 70))
        XCTAssertEqual(evidence.margin?.left, 8)
        XCTAssertEqual(evidence.parentPadding?.left, 16)
        XCTAssertNil(evidence.padding)
        // Numeric equality is not promoted to a causal attribution.
        XCTAssertFalse(PageInspection.SpacingEvidence.explanation.isEmpty)
    }

    func testMissingAndZeroPropertiesAreDifferent() {
        let unknown = node(nil)
        XCTAssertNil(PageInspection.SpacingEvidence(node: unknown).margin)
        XCTAssertNil(PageInspection.SpacingEvidence(node: unknown).parentOffsets)
        let zero = node(nil, properties: insets("padding:mPadding", ["Left", "Top", "Right", "Bottom"], [0, 0, 0, 0]))
        XCTAssertEqual(PageInspection.SpacingEvidence(node: zero).padding, .init(left: 0, top: 0, right: 0, bottom: 0))
        let partial = node(nil, properties: ["padding:mPaddingLeft": "16"])
        XCTAssertNil(PageInspection.SpacingEvidence(node: partial).padding)
    }

    func testOverflowKeepsSignedOffsets() {
        let parent = node(.init(x: 100, y: 100, width: 50, height: 50))
        let child = node(.init(x: 90, y: 95, width: 70, height: 80))
        parent.add(child)
        XCTAssertEqual(PageInspection.SpacingEvidence(node: child).parentOffsets,
                       .init(left: -10, top: -5, right: -10, bottom: -25))
    }

    func testAccessibilityComposeNodeDoesNotInventProperties() throws {
        let snapshot = try PageInspection.parseUIAutomatorDump("""
        <hierarchy><node class="android.view.View" bounds="[0,0][100,100]">
        <node class="android.view.View" bounds="[16,16][84,84]" /></node></hierarchy>
        """)
        let evidence = PageInspection.SpacingEvidence(node: snapshot.windows[0].roots[0].children[0])
        XCTAssertEqual(evidence.parentOffsets?.left, 16)
        XCTAssertNil(evidence.margin)
        XCTAssertNil(evidence.padding)
        XCTAssertNil(evidence.parentPadding)
    }
}
