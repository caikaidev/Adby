import XCTest
@testable import AdbyCore

final class ComposeCaptureModelTests: XCTestCase {
    typealias P = PageInspection

    func testParsersReportBoundsKind() throws {
        let native = try nativeSnapshot()
        XCTAssertEqual(native.boundsKind, .layout)
        XCTAssertEqual(native.boundsCompleteness, .full)
        XCTAssertEqual(native.pageKind, .unconfirmed)

        let accessibility = try P.parseUIAutomatorDump("""
        <hierarchy><node class="android.view.View" bounds="[0,0][320,640]" /></hierarchy>
        """)
        XCTAssertEqual(accessibility.boundsKind, .accessibility)
        XCTAssertEqual(accessibility.boundsCompleteness, .unknown)
    }

    func testClassifiesXMLPage() throws {
        XCTAssertEqual(P.Snapshot.classifyPage(native: try nativeSnapshot(compose: false), accessibility: nil,
                                           package: "com.demo"), .xml)
    }

    func testClassifiesComposeHostOnly() throws {
        let native = try nativeSnapshot()
        let sameBounds = try accessibilitySnapshot("""
        <node class="android.view.View" package="com.demo" bounds="[0,40][320,640]" />
        """)
        XCTAssertEqual(P.Snapshot.classifyPage(native: native, accessibility: sameBounds, package: "com.demo"),
                       .composeHostOnly)
    }

    func testClassifiesFinerComposeSemantics() throws {
        let native = try nativeSnapshot()
        let finer = try accessibilitySnapshot("""
        <node class="android.view.View" package="com.demo" text="Profile" bounds="[24,70][120,110]" />
        """)
        XCTAssertEqual(P.Snapshot.classifyPage(native: native, accessibility: finer, package: "com.demo"),
                       .composeSemantics)
    }

    func testClassifiesMixedPageWithContentOutsideHost() throws {
        let native = try nativeSnapshot(extraXML: """
        android.widget.TextView@3 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=2,40 text:mText=4,Home
        """)
        let finer = try accessibilitySnapshot("""
        <node class="android.view.View" package="com.demo" text="Profile" bounds="[24,70][120,110]" />
        """)
        XCTAssertEqual(P.Snapshot.classifyPage(native: native, accessibility: finer, package: "com.demo"), .mixed)
    }

    func testAccessibilityOnlyCaptureIsUnconfirmed() throws {
        let accessibility = try accessibilitySnapshot("""
        <node class="android.view.View" package="com.demo" text="Profile" bounds="[24,70][120,110]" />
        """)
        XCTAssertEqual(P.Snapshot.classifyPage(native: nil, accessibility: accessibility, package: "com.demo"),
                       .unconfirmed)
    }

    func testRectRelationsAndIntersection() {
        let a = P.Rect(x: 0, y: 0, width: 100, height: 100)
        let b = P.Rect(x: 120, y: 10, width: 20, height: 20)
        XCTAssertEqual(P.relation(from: a, to: b), .separate)
        XCTAssertNil(P.intersection(a, b))

        let touching = P.Rect(x: 100, y: 10, width: 20, height: 20)
        XCTAssertEqual(P.relation(from: a, to: touching), .touching)

        let overlapping = P.Rect(x: 60, y: 60, width: 80, height: 80)
        XCTAssertEqual(P.relation(from: a, to: overlapping), .overlapping)
        XCTAssertEqual(P.intersection(a, overlapping), P.Rect(x: 60, y: 60, width: 40, height: 40))

        let inner = P.Rect(x: 10, y: 10, width: 20, height: 20)
        XCTAssertEqual(P.relation(from: a, to: inner), .contains)
        XCTAssertEqual(P.relation(from: inner, to: a), .contains)
        XCTAssertEqual(P.relation(from: a, to: a), .equal)
        XCTAssertEqual(P.intersection(a, a), a)
    }

    /// Edge offsets still exist for later inspection, but the UI must not present
    /// them as a gap by default.
    func testMeasureStillReportsEdgeOffsetsForOverlap() {
        let a = P.Rect(x: 0, y: 0, width: 100, height: 100)
        let b = P.Rect(x: 60, y: 60, width: 80, height: 80)
        let lines = P.measure(from: a, to: b)
        XCTAssertEqual(Set(lines.map(\.kind)), [.leading, .trailing])
        XCTAssertEqual(lines.map(\.axis), [.horizontal, .horizontal, .vertical, .vertical])
    }

    func testCandidatesPutEqualAreaLaterSiblingsFirst() throws {
        let snapshot = try P.parseUIAutomatorDump("""
        <hierarchy><node class="android.widget.FrameLayout" package="com.demo" bounds="[0,0][100,100]">
        <node class="android.view.View" package="com.demo" text="a" bounds="[0,0][50,50]" />
        <node class="android.view.View" package="com.demo" text="b" bounds="[0,0][50,50]" />
        </node></hierarchy>
        """)
        let candidates = snapshot.candidates(x: 10, y: 10, applicationOnly: true)
        XCTAssertEqual(candidates.map(\.text), ["b", "a", ""])
        XCTAssertTrue(snapshot.hitTest(x: 10, y: 10, applicationOnly: true) === candidates[0])
    }

    func testCompactMeasurementSummaryOnlyForCrowdedLines() {
        let horizontal = P.MeasureLine(axis: .horizontal, kind: .gap, x1: 0, y1: 0, x2: 10, y2: 0)
        let vertical = P.MeasureLine(axis: .vertical, kind: .gap, x1: 20, y1: 0, x2: 20, y2: 4)
        XCTAssertEqual(P.compactMeasurementSummary([horizontal, vertical], density: 160), "↔ 10 · ↕ 4 dp")
        XCTAssertNil(P.compactMeasurementSummary([horizontal], density: 160))

        let wide = P.MeasureLine(axis: .horizontal, kind: .gap, x1: 0, y1: 0, x2: 30, y2: 0)
        XCTAssertNil(P.compactMeasurementSummary([wide, vertical], density: 160))
        XCTAssertNil(P.compactMeasurementSummary([horizontal, vertical], density: 0))
    }

    func testDisplaySizePrefersOverrideAndAcceptsRotation() {
        let size = P.parseDisplaySize("""
        Physical size: 1200x2670
        Override size: 1080x2400
        """)
        XCTAssertEqual(size, .init(width: 1080, height: 2400))
        XCTAssertTrue(size!.matchesScreenshot(width: 1080, height: 2400))
        XCTAssertTrue(size!.matchesScreenshot(width: 2400, height: 1080))
        XCTAssertFalse(size!.matchesScreenshot(width: 1200, height: 2670))
        XCTAssertNil(P.parseDisplaySize("garbage"))
    }

    func testAccessibilityPropertiesDoNotInventParentInset() throws {
        let snapshot = try accessibilitySnapshot("""
        <node class="android.view.View" package="com.demo" text="Profile" bounds="[24,70][120,110]" />
        """)
        let profile = snapshot.nodes(applicationOnly: true).first { $0.text == "Profile" }!
        let actual = DesignReview.actualProperties(of: profile, density: 320)
        XCTAssertNotNil(actual.first { $0.key == "size" })
        XCTAssertNil(actual.first { $0.key == "parentInset" })
        XCTAssertNil(actual.first { $0.key == "margin" })
        XCTAssertNil(actual.first { $0.key == "padding" })
    }

    private func nativeSnapshot(compose: Bool = true, extraXML: String = "") throws -> P.Snapshot {
        let dump = """
        android.widget.FrameLayout@1 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=3,640
        \(compose ? "androidx.compose.ui.platform.AndroidComposeView@2 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=2,40 layout:getWidth()=3,320 layout:getHeight()=3,600 getVisibility()=7,VISIBLE" : "")
        \(extraXML)
        DONE.
        """
        return try P.parseViewDumps([("Demo", Data(dump.utf8))], package: "com.demo")
    }

    private func accessibilitySnapshot(_ children: String) throws -> P.Snapshot {
        try P.parseUIAutomatorDump("""
        <hierarchy><node class="android.widget.FrameLayout" package="com.demo" bounds="[0,0][320,640]">
        \(children)
        </node></hierarchy>
        """)
    }
}
