import XCTest
@testable import AdbyCore

final class ReviewFragmentTests: XCTestCase {
    override func setUp() { Localization.shared.use(.english) }
    override func tearDown() { Localization.shared.use(.english) }

    private func fragment(_ name: String, depth: Int, tag: String, id: String) -> DesignReview.Fragment {
        .init(PageInspection.FragmentInfo(name: name, tag: tag, depth: depth,
            viewClass: "android.widget.FrameLayout", viewHash: "ephemeral",
            viewIDName: id, viewWidth: 1080, viewHeight: 1800))
    }

    private func session() -> DesignReview.Session {
        let details = [
            fragment("com.example.HostFragment", depth: 0, tag: "host", id: "host"),
            fragment("com.example.ContentFragment", depth: 1, tag: "main", id: "content"),
            fragment("com.example.ContentFragment", depth: 0, tag: "sidebar", id: "sidebar")
        ]
        return .init(id: "session", project: "/example/app", device: "example-device",
            createdAt: Date(timeIntervalSince1970: 1700000000), pages: [
                .init(id: "page", activity: "com.example.MainActivity", package: "com.example",
                      fragments: details.map(\.name), density: 320, screenWidth: 1080, screenHeight: 1920,
                      screenshot: "page.png", capturedAt: Date(timeIntervalSince1970: 1700000000),
                      fragmentDetails: details)
            ])
    }

    func testMarkdownKeepsNestedAndSiblingFragmentsDistinctWithTagsAndRootViews() {
        let md = DesignReview.markdown(session())
        XCTAssertTrue(md.contains("- Activity: `com.example.MainActivity`"))
        XCTAssertTrue(md.contains("- Visible Fragments (3):"))
        XCTAssertTrue(md.contains("\n  - `com.example.HostFragment` · tag=`host`"))
        XCTAssertTrue(md.contains("\n    - `com.example.ContentFragment` · tag=`main`"))
        XCTAssertTrue(md.contains("\n  - `com.example.ContentFragment` · tag=`sidebar`"))
        XCTAssertTrue(md.contains("Root View: `android.widget.FrameLayout` · id=`content` · 1080 × 1800 px"))
        XCTAssertFalse(md.contains("ephemeral"))
    }

    func testLegacyNamesDoNotInventHierarchyAndUnknownDiffersFromEmptyRead() {
        var value = session()
        value.pages[0].fragmentDetails = nil
        let legacy = DesignReview.markdown(value)
        XCTAssertTrue(legacy.contains("Fragment: `com.example.HostFragment`, `com.example.ContentFragment`"))
        XCTAssertTrue(legacy.contains("do not infer nesting"))
        XCTAssertFalse(legacy.contains(" › "))
        value.pages[0].fragments = []
        XCTAssertTrue(DesignReview.markdown(value).contains("read pending or failed"))
        value.pages[0].fragmentDetails = []
        let empty = DesignReview.markdown(value)
        XCTAssertTrue(empty.contains("No visible app Fragments"))
        XCTAssertFalse(empty.contains("read pending or failed"))
    }

    func testFragmentDetailsRoundTripAndAppearInExportJSON() throws {
        let value = session()
        XCTAssertEqual(try DesignReview.decodeSession(DesignReview.encoder().encode(value)), value)
        let exported = try XCTUnwrap(JSONSerialization.jsonObject(with: DesignReview.exportJSON(value)) as? [String: Any])
        let pages = try XCTUnwrap(exported["pages"] as? [[String: Any]])
        let details = try XCTUnwrap(pages[0]["fragmentDetails"] as? [[String: Any]])
        XCTAssertEqual(details.count, 3)
        XCTAssertEqual(details[1]["depth"] as? Int, 1)
        XCTAssertEqual(details[2]["tag"] as? String, "sidebar")
        XCTAssertNil(details[0]["viewHash"])
    }

    func testUnknownOwnerIsExplicitAndBothMeasurementEndpointsAreReported() {
        let bounds = PageInspection.Rect(x: 0, y: 0, width: 100, height: 100)
        var a = DesignReview.Annotation(category: .layout, severity: .major, comment: "Example",
            target: .init(kind: .measure, locator: .init(className: "android.view.View"),
                          other: .init(className: "android.view.View", fragment: "com.example.SidebarFragment"),
                          bounds: bounds), crop: bounds)
        let unknown = DesignReview.annotationMarkdown(a, options: .init()).joined(separator: "\n")
        XCTAssertTrue(unknown.contains("Owning Fragment not identified"))
        XCTAssertTrue(unknown.contains("Owning Fragment: `com.example.SidebarFragment`"))
        a.target.locator?.fragment = "com.example.ContentFragment"
        let known = DesignReview.annotationMarkdown(a, options: .init()).joined(separator: "\n")
        XCTAssertTrue(known.contains("Owning Fragment: `com.example.ContentFragment`"))
        XCTAssertFalse(known.contains("Owning Fragment not identified"))
    }

    func testChineseFragmentDetails() {
        Localization.shared.use(.simplifiedChinese)
        let md = DesignReview.markdown(session())
        XCTAssertTrue(md.contains("当前可见 Fragment（3 个）"))
        XCTAssertTrue(md.contains("根 View：`android.widget.FrameLayout`"))
    }
}
