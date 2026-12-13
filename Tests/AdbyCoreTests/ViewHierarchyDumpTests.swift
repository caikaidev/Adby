import XCTest
@testable import AdbyCore

final class ViewHierarchyDumpTests: XCTestCase {
    typealias P = PageInspection

    private func props(_ pairs: [(String, String)]) -> String {
        pairs.map { "\($0.0)=\($0.1.utf16.count),\($0.1)" }.joined(separator: " ")
    }

    private func view(_ depth: Int, _ head: String, x: Int, y: Int, w: Int, h: Int, _ extra: [(String, String)] = []) -> String {
        String(repeating: " ", count: depth) + head + " " + props([
            ("layout:getLocationOnScreen_x()", String(x)), ("layout:getLocationOnScreen_y()", String(y)),
            ("layout:getWidth()", String(w)), ("layout:getHeight()", String(h)),
        ] + extra) + " \n"
    }

    func testParsesTreeBoundsAndProperties() throws {
        let dump = view(0, "com.android.internal.policy.DecorView@9391229", x: 0, y: 0, w: 1080, h: 2340, [("mID", "NO_ID")])
            + view(1, "androidx.constraintlayout.widget.ConstraintLayout@aa01", x: 0, y: 100, w: 1080, h: 600, [("mID", "id/root")])
            + view(2, "androidx.appcompat.widget.AppCompatTextView@bb02", x: 45, y: 145, w: 300, h: 60, [
                ("mID", "id/tv_title"),
                // Spaces, a newline and a non-BMP character: lengths are UTF-16 units.
                ("text:mText", "你好 世界\n第二行 😀"),
                ("text:getTextSize()", "45.0"), ("text:getScaledTextSize()", "16.0"),
                ("text:mCurTextColor", "-16777216"), ("text:getTypefaceStyle()", "BOLD"),
                ("layout:layout_leftMargin", "45"), ("layout:layout_topMargin", "45"),
                ("layout:layout_rightMargin", "0"), ("layout:layout_bottomMargin", "3"),
                ("padding:mPaddingLeft", "0"), ("padding:mPaddingTop", "8"), ("padding:mPaddingRight", "0"), ("padding:mPaddingBottom", "8"),
                ("bg_state_mUseColor", "-2130706433"), ("accessibility:getContentDescription()", "null"),
            ])
            + view(2, "android.view.View@cc03", x: 0, y: 300, w: 1080, h: 2, [("getVisibility()", "GONE")])
            + view(1, "android.widget.FrameLayout@dd04", x: 0, y: 700, w: 1080, h: 200, [("getVisibility()", "INVISIBLE")])
            + view(2, "android.widget.TextView@ee05", x: 0, y: 700, w: 100, h: 100)
            + "DONE.\n"
        var nextID = 10
        let roots = try P.parseViewDump(Data(dump.utf8), package: "com.demo", nextID: &nextID)
        XCTAssertEqual(roots.count, 1)
        XCTAssertEqual(nextID, 16)
        let root = roots[0]
        XCTAssertEqual(root.resourceID, "")
        let layout = root.children[0]
        XCTAssertEqual(layout.viewHash, "aa01")
        XCTAssertEqual(layout.children.count, 2)
        let title = layout.children[0]
        XCTAssertEqual(title.className, "androidx.appcompat.widget.AppCompatTextView")
        XCTAssertEqual(title.resourceID, "com.demo:id/tv_title")
        XCTAssertEqual(title.idName, "tv_title")
        XCTAssertEqual(title.text, "你好 世界\n第二行 😀")
        XCTAssertEqual(title.contentDescription, "")
        XCTAssertEqual(title.bounds, P.Rect(x: 45, y: 145, width: 300, height: 60))
        XCTAssertEqual(title.margins, P.Insets(left: 45, top: 45, right: 0, bottom: 3))
        XCTAssertEqual(title.padding, P.Insets(left: 0, top: 8, right: 0, bottom: 8))
        XCTAssertEqual(title.textSizeSP, 16)
        XCTAssertEqual(title.textSizePx, 45)
        XCTAssertEqual(title.textColor, 0xFF00_0000)
        XCTAssertEqual(title.backgroundColor, 0x80FF_FFFF)
        XCTAssertEqual(title.typefaceStyle, "BOLD")
        XCTAssertTrue(title.isVisible)
        XCTAssertFalse(layout.children[1].isVisible, "GONE")
        XCTAssertFalse(root.children[1].children[0].isVisible, "child of INVISIBLE")

        let snapshot = try P.parseViewDumps([("com.demo/com.demo.MainActivity/android.view.ViewRootImpl@1", Data(dump.utf8))], package: "com.demo")
        XCTAssertEqual(snapshot.windows[0].title, "MainActivity")
        XCTAssertEqual(snapshot.hitTest(x: 50, y: 150, applicationOnly: true)?.idName, "tv_title")
        // The hidden TextView at 0,700 must not be hit.
        XCTAssertEqual(snapshot.hitTest(x: 10, y: 750, applicationOnly: true)?.className, "com.android.internal.policy.DecorView")
    }

    func testRejectsMalformedDump() {
        var nextID = 0
        XCTAssertThrowsError(try P.parseViewDump(Data("Cls@1 key\n".utf8), package: "p", nextID: &nextID))
        XCTAssertThrowsError(try P.parseViewDump(Data("Invalid View Root".utf8), package: "p", nextID: &nextID))
    }

    func testOwningFragmentMatchesViewHash() throws {
        let dump = view(0, "android.widget.FrameLayout@1", x: 0, y: 0, w: 1080, h: 2340)
            + view(1, "androidx.constraintlayout.widget.ConstraintLayout@abc123", x: 0, y: 0, w: 1080, h: 2340)
            + view(2, "android.widget.TextView@2", x: 0, y: 0, w: 10, h: 10)
            + "DONE.\n"
        var nextID = 0
        // Parents are weak; the roots must stay alive.
        let roots = try P.parseViewDump(Data(dump.utf8), package: "p", nextID: &nextID)
        defer { withExtendedLifetime(roots) {} }
        let leaf = roots[0].children[0].children[0]
        let dumpsys = """
        TASK 1 id=1
          ACTIVITY com.demo/.MainActivity 1 pid=1
            Added Fragments:
              #0: HomeFragment{11 (u) tag=home}
                mState=7 mIndex=-1
                mHidden=false
                mView=androidx.constraintlayout.widget.ConstraintLayout{abc123 V.E...... ........ 0,0-1080,2340}
              #1: OtherFragment{22 (u) tag=other}
                mState=7
                mHidden=false
                mView=androidx.constraintlayout.widget.ConstraintLayout{def456 V.E...... ........ 0,0-1080,2340}
        """
        let activity = P.ActivityName(package: "com.demo", className: "com.demo.MainActivity")
        let fragments = P.parseVisibleFragments(dumpsysTop: dumpsys, activity: activity)
        XCTAssertEqual(fragments.map(\.viewHash), ["abc123", "def456"])
        // Both have the same size and class; only the hash tells them apart.
        XCTAssertEqual(P.owningFragment(of: leaf, in: fragments)?.name, "HomeFragment")
    }

    func testFormatPXSnapsToWholeDP() {
        // 450 dpi: 1dp = 2.8125px.
        XCTAssertEqual(P.formatPX(45, density: 450), "16")   // 16dp -> 45px
        XCTAssertEqual(P.formatPX(3, density: 450), "1")
        XCTAssertEqual(P.formatPX(413, density: 450), "147") // round(413.4)
        XCTAssertEqual(P.formatPX(414, density: 450), "147.2") // no whole dp gives 414px
        XCTAssertEqual(P.formatPX(1080, density: 450), "384")
        XCTAssertEqual(P.formatPX(-45, density: 450), "-16")
        XCTAssertEqual(P.formatPX(0, density: 450), "0")
        XCTAssertEqual(P.formatPX(48, density: 480), "16")
        XCTAssertEqual(P.formatPX(1, density: 160), "1")
    }

    func testMeasureGapsAndInsets() {
        let a = P.Rect(x: 0, y: 0, width: 100, height: 50)
        // b to the right with partial vertical overlap: one horizontal gap, edge offsets vertically.
        let right = P.measure(from: a, to: P.Rect(x: 130, y: 20, width: 50, height: 50))
        XCTAssertEqual(right.first, P.MeasureLine(axis: .horizontal, kind: .gap, x1: 100, y1: 35, x2: 130, y2: 35))
        XCTAssertEqual(right.dropFirst().map(\.length), [20, 20])
        // b below: vertical gap plus left/right offsets.
        let below = P.measure(from: a, to: P.Rect(x: 10, y: 80, width: 60, height: 20))
        XCTAssertEqual(below.map(\.kind), [.leading, .trailing, .gap])
        XCTAssertEqual(below.map(\.length), [10, 30, 30])
        XCTAssertEqual(below.last, P.MeasureLine(axis: .vertical, kind: .gap, x1: 40, y1: 50, x2: 40, y2: 80))
        // Container: four insets.
        let container = P.measure(from: P.Rect(x: 10, y: 20, width: 50, height: 10), to: P.Rect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(container.map(\.length), [10, 40, 20, 70])
        // Same rect: nothing to show.
        XCTAssertTrue(P.measure(from: a, to: a).isEmpty)
    }

    func testExactColorMatchIncludesAlpha() {
        let output = """
        /p/values/colors.xml:2:<color name="black">#000000</color>
        /p/values/colors.xml:3:<color name="black_50">#80000000</color>
        /p/values/colors.xml:4:<color name="near_black">#010101</color>
        """
        let resources = P.parseColorResources(output)
        XCTAssertEqual(P.matchExactColor(0xFF00_0000, in: resources).map(\.resource.name), ["black"])
        XCTAssertEqual(P.matchExactColor(0x8000_0000, in: resources).map(\.resource.name), ["black_50"])
        XCTAssertEqual(P.hexARGB(0xFF12_3456), "#123456")
        XCTAssertEqual(P.hexARGB(0x8012_3456), "#80123456")
    }

    func testJDWPEncoding() {
        XCTAssertEqual(Array(JDWPViewDump.jdwpString("ab")), [0, 0, 0, 2, 0, 0x61, 0, 0x62])
        let list = JDWPViewDump.be32(2) + JDWPViewDump.jdwpString("w1") + JDWPViewDump.jdwpString("窗口")
        XCTAssertEqual(JDWPViewDump.readStrings(list), ["w1", "窗口"])
    }
}
