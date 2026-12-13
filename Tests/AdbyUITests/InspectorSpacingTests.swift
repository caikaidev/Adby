import XCTest
@testable import AdbyCore
@testable import Adby

@MainActor
final class InspectorSpacingTests: XCTestCase {
    func testCopiedSummaryPreservesZeroUnknownAndParentOwnership() {
        Localization.shared.use(.english)
        let parent = PageInspection.Node(id: 0, className: "android.widget.FrameLayout", resourceID: "app:id/container",
            text: "", contentDescription: "", bounds: .init(x: 0, y: 0, width: 100, height: 100),
            hidden: false, depth: 0, properties: [
                "padding:mPaddingLeft": "16", "padding:mPaddingTop": "16",
                "padding:mPaddingRight": "16", "padding:mPaddingBottom": "16"
            ])
        let child = PageInspection.Node(id: 1, className: "android.view.View", resourceID: "", text: "",
            contentDescription: "", bounds: .init(x: 24, y: 24, width: 50, height: 50),
            hidden: false, depth: 1, properties: [
                "layout:layout_leftMargin": "0", "layout:layout_topMargin": "0",
                "layout:layout_rightMargin": "0", "layout:layout_bottomMargin": "0"
            ])
        parent.add(child)
        let model = PageInspectorModel()
        let summary = model.summary(for: child)
        // No capture means density is unknown; available properties still differ
        // from unavailable properties and must retain their owner.
        XCTAssertTrue(summary.contains("Margin: All sides ? dp"))
        XCTAssertTrue(summary.contains("Padding: Unavailable"))
        XCTAssertTrue(summary.contains("Parent Padding (#container): All sides ? dp"))
        XCTAssertTrue(summary.contains(PageInspection.SpacingEvidence.explanation))
        XCTAssertTrue(summary.contains("Inset in parent:"))
    }

    func testAccessibilitySummaryExplainsComposeLimitWithoutInventingMargin() throws {
        Localization.shared.use(.english)
        let snapshot = try PageInspection.parseUIAutomatorDump("""
        <hierarchy><node class="android.view.View" bounds="[0,0][100,100]" /></hierarchy>
        """)
        let model = PageInspectorModel()
        let summary = model.summary(for: snapshot.windows[0].roots[0])
        XCTAssertTrue(summary.contains("Margin: Unavailable"))
        XCTAssertTrue(summary.contains(PageInspection.SpacingEvidence.unavailableExplanation))
    }
}
