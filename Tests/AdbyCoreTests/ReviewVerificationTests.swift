import XCTest
@testable import AdbyCore

final class ReviewVerificationTests: XCTestCase {
    typealias P = PageInspection
    typealias R = DesignReview

    override func setUp() {
        super.setUp()
        Localization.shared.use(.english)
    }

    // MARK: Fixture

    private func view(_ depth: Int, _ head: String, x: Int, y: Int, w: Int, h: Int, _ extra: [String] = []) -> String {
        let props = [
            ("layout:getLocationOnScreen_x()", String(x)),
            ("layout:getLocationOnScreen_y()", String(y)),
            ("layout:getWidth()", String(w)),
            ("layout:getHeight()", String(h))
        ] + extra.map { entry -> (String, String) in
            let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
        }
        let body = props.map { "\($0.0)=\($0.1.utf16.count),\($0.1)" }.joined(separator: " ")
        return String(repeating: " ", count: depth) + head + " " + body + " \n"
    }

    /// 1080×2340 at 480 dpi (1dp = 3px).
    private func snapshot(titleX: Int = 45) throws -> P.Snapshot {
        let dump = view(0, "com.android.internal.policy.DecorView@1", x: 0, y: 0, w: 1080, h: 2340)
            + view(1, "android.widget.LinearLayout@2", x: 0, y: 100, w: 1080, h: 600, ["mID=id/top_bar"])
            + view(2, "android.widget.TextView@3", x: titleX, y: 145, w: 300, h: 60, [
                "mID=id/tv_title", "text:mText=Settings",
                "text:getTextSize()=39.0", "text:getScaledTextSize()=13.0",
                "text:mCurTextColor=-16777216", "text:getTypefaceStyle()=NORMAL",
                "layout:layout_width=WRAP_CONTENT", "layout:layout_height=60"
            ])
            + "DONE.\n"
        return try P.parseViewDumps([("com.demo/com.demo.SettingsActivity/android.view.ViewRootImpl@1", Data(dump.utf8))],
                                    package: "com.demo")
    }

    private func annotation(from snapshot: P.Snapshot, expected: String, focus: String?) -> R.Annotation {
        let node = snapshot.nodes(applicationOnly: true).first { $0.idName == "tv_title" }!
        let target = R.Target(kind: .node, locator: R.Locator(node: node, fragment: "SettingsFragment"), bounds: node.bounds!)
        return R.Annotation(id: "A1", category: .typography, severity: .major, comment: "Title text size",
                             expected: expected, focus: focus,
                             actual: R.actualProperties(of: node, density: 480),
                             target: target,
                             crop: R.cropRect(for: node.bounds!, screenWidth: 1080, screenHeight: 2340))
    }

    // MARK: Value comparison

    func testValueComparison() {
        XCTAssertTrue(ReviewVerification.matches(expected: "14sp", actual: "14sp · BOLD"))
        XCTAssertTrue(ReviewVerification.matches(expected: "8dp", actual: "8"))
        XCTAssertTrue(ReviewVerification.matches(expected: "8", actual: "8dp"))
        XCTAssertTrue(ReviewVerification.matches(expected: "8dp", actual: "8.0dp"))
        XCTAssertFalse(ReviewVerification.matches(expected: "8", actual: "12dp"))
        XCTAssertFalse(ReviewVerification.matches(expected: "8", actual: "80px"), "prefix must not pass numeric values")
        XCTAssertTrue(ReviewVerification.matches(expected: "#FF0000", actual: "#ff0000 (red)"))
        XCTAssertFalse(ReviewVerification.matches(expected: "#00FF00", actual: "#FF0000 (red)"))
        XCTAssertFalse(ReviewVerification.matches(expected: "", actual: "14sp"))
    }

    // MARK: Verification

    func testPassedNodeVerification() throws {
        let original = try snapshot()
        let a = annotation(from: original, expected: "13sp", focus: "textSize")
        let fresh = try snapshot()
        let outcome = ReviewVerification.verify(a, in: fresh.nodes(applicationOnly: true), density: 480, boundsKind: .layout)
        XCTAssertEqual(outcome.verdict, .passed)
        XCTAssertEqual(outcome.detail, "Text Size = 13sp")
        XCTAssertNotNil(outcome.matchedBounds)
    }

    func testFailedNodeVerification() throws {
        let original = try snapshot()
        let a = annotation(from: original, expected: "16sp", focus: "textSize")
        let fresh = try snapshot()
        let outcome = ReviewVerification.verify(a, in: fresh.nodes(applicationOnly: true), density: 480, boundsKind: .layout)
        XCTAssertEqual(outcome.verdict, .failed)
        XCTAssertTrue(outcome.detail.contains("13sp"), outcome.detail)
        XCTAssertTrue(outcome.detail.contains("16sp"), outcome.detail)
        XCTAssertEqual(outcome.actual, "13sp")
    }

    func testMovedViewStillFound() throws {
        let original = try snapshot()
        let a = annotation(from: original, expected: "13sp", focus: "textSize")
        let fresh = try snapshot(titleX: 120)
        let outcome = ReviewVerification.verify(a, in: fresh.nodes(applicationOnly: true), density: 480, boundsKind: .layout)
        XCTAssertEqual(outcome.verdict, .passed, "identity comes from the locator, not the old bounds")
    }

    func testMissingView() throws {
        let original = try snapshot()
        let a = annotation(from: original, expected: "13sp", focus: "textSize")
        let outcome = ReviewVerification.verify(a, in: [], density: 480, boundsKind: .layout)
        XCTAssertEqual(outcome.verdict, .notFound)
        XCTAssertNil(outcome.matchedBounds)
    }

    func testRegionIsManual() throws {
        let original = try snapshot()
        let bounds = P.Rect(x: 10, y: 10, width: 100, height: 100)
        let a = R.Annotation(id: "R1", category: .image, severity: .minor, comment: "Avatar",
                             target: .init(kind: .region, locator: nil, bounds: bounds),
                             crop: bounds)
        let outcome = ReviewVerification.verify(a, in: original.nodes(applicationOnly: true), density: 480, boundsKind: .layout)
        XCTAssertEqual(outcome.verdict, .manual)
        XCTAssertEqual(outcome.matchedBounds, bounds)
    }

    func testFreeTextIsManual() throws {
        let original = try snapshot()
        let a = annotation(from: original, expected: "", focus: nil)
        let outcome = ReviewVerification.verify(a, in: original.nodes(applicationOnly: true), density: 480, boundsKind: .layout)
        XCTAssertEqual(outcome.verdict, .manual)
    }

    func testAccessibilityOrUnknownBoundsAreNeverAutoCompared() throws {
        let original = try snapshot()
        let node = original.nodes(applicationOnly: true).first { $0.idName == "tv_title" }!
        let accessibility = R.Annotation(
            id: "A9", category: .typography, severity: .major, comment: "Title",
            expected: "13sp", focus: "textSize",
            target: .init(kind: .node, locator: R.Locator(node: node, fragment: nil), bounds: node.bounds!,
                          boundsKind: .accessibility),
            crop: R.cropRect(for: node.bounds!, screenWidth: 1080, screenHeight: 2340))
        XCTAssertEqual(ReviewVerification.verify(accessibility, in: original.nodes(applicationOnly: true),
                                                 density: 480, boundsKind: .layout).verdict, .manual)

        let layout = annotation(from: original, expected: "13sp", focus: "textSize")
        XCTAssertEqual(ReviewVerification.verify(layout, in: original.nodes(applicationOnly: true),
                                                 density: 480, boundsKind: .accessibility).verdict, .manual)
        XCTAssertEqual(ReviewVerification.verify(layout, in: original.nodes(applicationOnly: true),
                                                 density: 480, boundsKind: .unknown).verdict, .manual)
    }

    func testPageChangedDuringCaptureIsManual() throws {
        let original = try snapshot()
        let a = annotation(from: original, expected: "13sp", focus: "textSize")
        let outcome = ReviewVerification.verify(a, in: original.nodes(applicationOnly: true), density: 480,
                                                boundsKind: .layout, pageChanged: true)
        XCTAssertEqual(outcome.verdict, .manual)
        XCTAssertTrue(outcome.detail.contains("changed"), outcome.detail)
    }

    // MARK: Message

    func testMessageReferencesNumbersOnly() throws {
        let session = R.Session(id: "S1", title: "Settings Page", project: "/tmp/demo", device: "emulator-5554")
        let outcomes = [
            ReviewVerification.Outcome(annotationID: "A1", number: 1, verdict: .passed,
                                       expected: "13sp", actual: "13sp", detail: "Text Size = 13sp",
                                       matchedBounds: nil),
            ReviewVerification.Outcome(annotationID: "A2", number: 2, verdict: .failed,
                                       expected: "8dp", actual: "12dp", detail: "Spacing = 12dp, expected 8dp",
                                       matchedBounds: nil)
        ]
        let text = ReviewVerification.message(outcomes, session: session, date: Date(timeIntervalSince1970: 1_793_966_400))
        XCTAssertTrue(text.contains("#1 passed"), text)
        XCTAssertTrue(text.contains("#2 still failing"), text)
        XCTAssertTrue(text.contains("1 of 2 annotations passed"), text)
    }
}
