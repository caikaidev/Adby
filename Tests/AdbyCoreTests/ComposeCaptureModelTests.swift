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

    func testNativeSiblingInsideComposeBoundsKeepsViewProperties() throws {
        let native = try nativeSnapshot(extraXML: """
        android.widget.TextView@3 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=2,40 layout:getWidth()=3,320 layout:getHeight()=2,32 text:mText=4,Home
        """)
        let accessibility = try accessibilitySnapshot("""
        <node class="android.view.View" text="Action" bounds="[20,100][150,148]" />
        <node class="android.widget.TextView" text="Home" bounds="[0,40][320,72]" />
        """)
        XCTAssertEqual(P.Snapshot.classifyPage(native: native, accessibility: accessibility, package: "com.demo"), .mixed)
        let merged = native.mergingComposeSemantics(accessibility, package: "com.demo")
        let home = try XCTUnwrap(merged.hitTest(x: 10, y: 55, applicationOnly: true))
        XCTAssertEqual(home.viewHash, "3")
        XCTAssertEqual(home.text, "Home")
        XCTAssertEqual(merged.nodes(applicationOnly: true).filter { $0.text == "Home" }.count, 1)
        let action = try XCTUnwrap(merged.hitTest(x: 60, y: 120, applicationOnly: true))
        XCTAssertEqual(action.text, "Action")
        XCTAssertEqual(action.boundsKind, .accessibility)
    }

    func testDecorBarBackgroundsDoNotMakeComposePageMixed() throws {
        let dump = """
        com.android.internal.policy.DecorView@1 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=3,640
         androidx.compose.ui.platform.AndroidComposeView@2 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=2,40 layout:getWidth()=3,320 layout:getHeight()=3,560
         android.view.View@3 mID=22,id/statusBarBackground layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=2,40
         android.view.View@4 mID=26,id/navigationBarBackground layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=3,600 layout:getWidth()=3,320 layout:getHeight()=2,40
        DONE.
        """
        let native = try P.parseViewDumps([("Demo", Data(dump.utf8))], package: "com.demo")
        XCTAssertFalse(native.hasLocalTargets())
        let finer = try accessibilitySnapshot("""
        <node text="Profile" bounds="[24,70][120,110]" />
        """)
        XCTAssertEqual(P.Snapshot.classifyPage(native: native, accessibility: finer, package: "com.demo"),
                       .composeSemantics)
        XCTAssertEqual(P.Snapshot.classifyPage(native: native, accessibility: nil, package: "com.demo"),
                       .composeHostOnly)
        let custom = try nativeSnapshot(extraXML: """
        android.view.View@3 mID=22,id/statusBarBackground layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=2,40
        """)
        XCTAssertEqual(P.Snapshot.classifyPage(native: custom, accessibility: finer, package: "com.demo"), .mixed)
    }

    func testMixedSpliceIgnoresHiddenActivityButRejectsAmbiguousVisibleWindows() throws {
        let foreground = nativeDump(extraXML: """
        android.widget.TextView@3 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=2,40 text:mText=4,Home
        """)
        let accessibility = try P.parseAndroidCLILayout(Data("""
        [{"window-title":"Demo","content":[{"bounds":"[0,0][320,640]","children":[
          {"package":"com.demo","text":"Profile","bounds":"[24,70][120,110]"}
        ]}]}]
        """.utf8))
        func merge(previous: Data) throws -> P.Snapshot {
            let native = try P.parseViewDumps([("FirstActivity", previous), ("MixedActivity", foreground)], package: "com.demo")
            return native.mergingComposeSemantics(accessibility, package: "com.demo")
        }
        let merged = try merge(previous: nativeDump(hidden: true))
        XCTAssertEqual(merged.windows.count, 2)
        XCTAssertFalse(merged.windows[0].allNodes.contains { $0.text == "Profile" })
        let nodes = merged.windows[1].allNodes
        XCTAssertTrue(nodes.contains { $0.text == "Home" })
        let profile = try XCTUnwrap(nodes.first { $0.text == "Profile" })
        XCTAssertEqual(profile.parent?.simpleClassName, "AndroidComposeView")
        XCTAssertEqual(profile.boundsKind, .accessibility)

        let ambiguous = try merge(previous: nativeDump())
        XCTAssertFalse(ambiguous.nodes(applicationOnly: true).contains { $0.text == "Profile" })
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

    func testLandscapeRotationAndIndependentScreenshotScales() throws {
        let tree = try P.parseUIAutomatorDump("""
        <hierarchy rotation="1"><node bounds="[100,200][300,280]" /></hierarchy>
        """)
        let space = P.captureSpace(screenshot: .init(width: 1200, height: 810),
                                   naturalDisplay: .init(width: 1080, height: 2400),
                                   displayInfo: nil, hierarchyRotation: tree.coordinateSpace?.rotation,
                                   density: 320, fontScale: nil)
        XCTAssertEqual(space.rotation, 1)
        XCTAssertEqual(space.width, 2400)
        XCTAssertEqual(space.height, 1080)
        let transform = P.CoordinateTransform(space)
        let bounds = try XCTUnwrap(tree.nodes(applicationOnly: true).first?.bounds)
        let scaled = transform.screenshotRect(bounds)
        XCTAssertEqual(scaled, .init(x: 50, y: 150, width: 100, height: 60))
        XCTAssertEqual(transform.displayRect(scaled), bounds)
        let point = transform.displayPoint(x: 145, y: 200)
        XCTAssertNotNil(tree.hitTest(x: point.x, y: point.y, applicationOnly: true))
    }

    func testDisplayInfoUsesDefaultDisplayOverride() throws {
        let info = try XCTUnwrap(P.parseDisplayInfo("""
        mOverrideDisplayInfo=DisplayInfo{"External", displayId 2, real 800 x 600, rotation 0, density 160}
        mBaseDisplayInfo=DisplayInfo{"Built-in", displayId 0, real 2400 x 1080, rotation 3, density 420}
        mOverrideDisplayInfo=DisplayInfo{"Built-in", displayId 0, real 1800 x 810, rotation 3, density 320 (420.0 x 420.0) dpi}
        """))
        XCTAssertEqual(info, .init(displayID: 0, width: 1800, height: 810, rotation: 3, density: 320))
    }

    func testCandidatesPreferForegroundBranchAndDemoteTouchPadding() throws {
        let snapshot = try accessibilitySnapshot("""
        <node text="underlay" bounds="[5,5][40,40]" />
        <node text="overlay" bounds="[0,0][150,150]">
          <node text="overlay child" bounds="[10,10][58,58]" />
        </node>
        """)
        XCTAssertEqual(snapshot.candidates(x: 15, y: 15, applicationOnly: true).map(\.text),
                       ["overlay child", "overlay", "underlay", ""])
        let hits = snapshot.candidates(x: 15, y: 15, applicationOnly: true) {
            $0.text == "overlay child" ? .init(x: 20, y: 20, width: 25, height: 25) : nil
        }
        XCTAssertEqual(hits.map(\.text), ["overlay", "underlay", "", "overlay child"])
    }

    func testPageSizedSiblingDoesNotMaskControlsButRemainsSelectable() throws {
        let snapshot = try accessibilitySnapshot("""
        <node class="android.view.View" bounds="[0,40][320,620]">
          <node class="android.widget.TextView" text="Title" bounds="[16,60][100,90]" />
          <node class="android.widget.Button" text="Save" bounds="[16,110][100,160]" />
        </node>
        <node class="android.view.View" resource-id="overlay" bounds="[0,40][320,620]" />
        """)
        let title = snapshot.candidates(x: 30, y: 80, applicationOnly: true)
        XCTAssertEqual(title.first?.text, "Title")
        XCTAssertEqual(title.map(\.idName), ["", "overlay", "", ""])
        XCTAssertEqual(snapshot.hitTest(x: 30, y: 130, applicationOnly: true)?.text, "Save")
        XCTAssertEqual(snapshot.hitTest(x: 200, y: 400, applicationOnly: true)?.idName, "overlay")
    }

    func testTouchPaddingStillBeatsPageWhenThereIsNoOtherContent() throws {
        let snapshot = try accessibilitySnapshot("""
        <node class="android.view.View" clickable="true" content-desc="Close" bounds="[20,60][68,108]" />
        """)
        let hits = snapshot.candidates(x: 22, y: 62, applicationOnly: true) {
            $0.isAccessibilityActionable ? .init(x: 30, y: 70, width: 28, height: 28) : nil
        }
        XCTAssertEqual(hits.map(\.contentDescription), ["Close", ""])
    }

    func testPageSizedDialogDoesNotExposeControlsInAnotherWindow() throws {
        let snapshot = try P.parseAndroidCLILayout(Data("""
        [{"type":"APPLICATION","layer":0,"content":[
           {"bounds":"[0,0][320,640]","children":[{"text":"Behind","bounds":"[10,50][80,90]"}]}]},
         {"type":"APPLICATION","layer":1,"content":[
           {"class":"android.widget.FrameLayout","bounds":"[0,0][320,640]"}]}]
        """.utf8))
        let hits = snapshot.candidates(x: 30, y: 70, applicationOnly: true)
        XCTAssertEqual(hits.map(\.simpleClassName), ["FrameLayout"])
    }

    func testPageOnlyCaptureCanGainControlsFromAccessibility() throws {
        let native = try nativeSnapshot(compose: false, extraXML: """
        com.demo.DrawingSurface@2 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=2,40 layout:getWidth()=3,320 layout:getHeight()=3,600
        """)
        XCTAssertFalse(native.hasVisibleComposeHost)
        XCTAssertFalse(native.hasLocalTargets())

        let wrappers = """
        <node package="com.demo" bounds="[0,40][320,640]" />
        <node package="com.demo" bounds="[20,60][80,120]" visible-to-user="false" />
        <node package="com.demo" bounds="[20,660][80,720]" />
        <node package="com.other" bounds="[20,60][80,120]" />
        <node package="com.demo" class="android.view.View" resource-id="android:id/statusBarBackground" bounds="[0,0][320,40]" />
        """
        XCTAssertFalse(try accessibilitySnapshot(wrappers).hasLocalTargets(package: "com.demo"))
        let finer = try accessibilitySnapshot(wrappers + """
        <node package="com.demo" text="Action" bounds="[0,60][320,120]" />
        """)
        XCTAssertTrue(finer.hasLocalTargets(package: "com.demo"))
        XCTAssertEqual(finer.hitTest(x: 100, y: 90, applicationOnly: true)?.text, "Action")
    }

    func testMixedSpliceKeepsNativeViewsAndScopesSemanticsToHost() throws {
        let native = try nativeSnapshot(extraXML: """
        android.widget.TextView@3 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=2,40 text:mText=4,Home
        """)
        let accessibility = try accessibilitySnapshot("""
        <node class="android.widget.TextView" text="Home" bounds="[0,0][320,40]" />
        <node class="android.view.View" bounds="[20,60][150,160]">
          <node text="Profile" clickable="true" bounds="[24,70][72,118]" />
        </node>
        <node package="com.other" text="External" bounds="[20,60][40,80]" />
        """)
        let merged = native.mergingComposeSemantics(accessibility, package: "com.demo")
        let nodes = merged.nodes(applicationOnly: true)
        let home = try XCTUnwrap(nodes.first { $0.text == "Home" })
        let profile = try XCTUnwrap(nodes.first { $0.text == "Profile" })
        XCTAssertEqual(home.boundsKind ?? merged.boundsKind, .layout)
        XCTAssertEqual(home.viewHash, "3")
        XCTAssertFalse(home.properties.isEmpty)
        XCTAssertEqual(profile.boundsKind, .accessibility)
        XCTAssertTrue(profile.isAccessibilityActionable)
        XCTAssertEqual(profile.ancestry.map(\.simpleClassName).prefix(2), ["FrameLayout", "AndroidComposeView"])
        XCTAssertEqual(profile.depth, profile.ancestry.count - 1)
        XCTAssertFalse(nodes.contains { $0.text == "External" })
        XCTAssertEqual(Set(nodes.map(\.id)).count, nodes.count)
        XCTAssertFalse(native.nodes(applicationOnly: true).contains { $0.text == "Profile" })
    }

    private func nativeSnapshot(compose: Bool = true, extraXML: String = "") throws -> P.Snapshot {
        try P.parseViewDumps([("Demo", nativeDump(compose: compose, extraXML: extraXML))], package: "com.demo")
    }

    private func nativeDump(compose: Bool = true, hidden: Bool = false, extraXML: String = "") -> Data {
        let dump = """
        android.widget.FrameLayout@1 getVisibility()=\(hidden ? "4,GONE" : "7,VISIBLE") layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=3,640
         \(compose ? "androidx.compose.ui.platform.AndroidComposeView@2 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=2,40 layout:getWidth()=3,320 layout:getHeight()=3,600 getVisibility()=7,VISIBLE" : "")
         \(extraXML)
        DONE.
        """
        return Data(dump.utf8)
    }

    private func accessibilitySnapshot(_ children: String) throws -> P.Snapshot {
        try P.parseUIAutomatorDump("""
        <hierarchy><node class="android.widget.FrameLayout" package="com.demo" bounds="[0,0][320,640]">
        \(children)
        </node></hierarchy>
        """)
    }
}
