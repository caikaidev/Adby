import XCTest
@testable import AdbyCore

final class DrawableLookupTests: XCTestCase {
    typealias P = PageInspection

    let layout = """
    <LinearLayout xmlns:android="http://schemas.android.com/apk/res/android">
        <ImageView
            android:id="@+id/moreIv"
            android:src="@drawable/ui_home_icon_add" />
        <ImageView
            android:id="@+id/searchIv"
            android:layout_width="@dimen/length_30"
            android:contentDescription="a > b"
            android:background="@drawable/bg_round"
            app:srcCompat="@drawable/ic_search"
            app:tint="@color/icon_gray" />
        <View android:layout_toEndOf="@id/searchIv" android:background="@drawable/divider" />
    </LinearLayout>
    """

    func testLayoutRefsComeOnlyFromTheDeclaringElement() {
        let refs = P.layoutDrawableRefs(xml: layout, path: "/p/res/layout/top.xml", viewID: "searchIv")
        XCTAssertEqual(refs.map(\.attribute), ["android:background", "app:srcCompat", "app:tint"])
        XCTAssertEqual(refs.map(\.value), ["@drawable/bg_round", "@drawable/ic_search", "@color/icon_gray"])
        XCTAssertEqual(refs.map(\.line), [9, 10, 11])
        XCTAssertEqual(refs[1].resourceType, "drawable")
        XCTAssertEqual(refs[1].resourceName, "ic_search")
        XCTAssertTrue(refs[2].isTint)
        XCTAssertTrue(P.layoutDrawableRefs(xml: layout, path: "x", viewID: "search").isEmpty)
    }

    func testCodeRefs() {
        let m = P.SourceMatch(path: "/p/A.kt", line: 12,
                              preview: "binding.searchIv.setImageResource(if (on) R.drawable.ic_on else R.mipmap.ic_off)")
        XCTAssertEqual(P.codeDrawableRefs(m).map(\.value), ["@drawable/ic_on", "@mipmap/ic_off"])
        XCTAssertEqual(P.codeDrawableRefs(m).first?.origin, .code)
        XCTAssertEqual(P.codeDrawableRefs(m).first?.attribute, "code")
    }

    func testDrawableFilesAndPreviewOrder() {
        let files = P.parseDrawableFiles("""
        /p/app/src/main/res/drawable/ic_search.xml
        /p/app/src/main/res/drawable-night-xxhdpi/ic_search.png
        /p/app/src/main/res/drawable-xhdpi/ic_search.png
        /p/app/src/main/res/drawable-xxhdpi/ic_search.webp
        /p/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png
        /p/app/src/main/res/drawable-xxhdpi/bg_chat.9.png
        /p/app/src/main/res/values/colors.xml
        """)
        XCTAssertEqual(files.count, 6)
        XCTAssertEqual(files.first { $0.path.hasSuffix(".9.png") }?.name, "bg_chat")
        XCTAssertEqual(files.first { $0.type == "mipmap" }?.name, "ic_launcher")
        let sorted = P.sortedDrawableFiles(files.filter { $0.name == "ic_search" && $0.type == "drawable" })
        XCTAssertEqual(sorted.map(\.qualifier), ["drawable-xxhdpi", "drawable-xhdpi", "drawable-night-xxhdpi", "drawable"])
    }

    func testDeviceSourceLayoutNarrowsDeclarations() {
        let matches = [
            P.SourceMatch(path: "/p/a/res/layout/home_top_bar.xml", line: 31, preview: #"android:id="@+id/searchIv""#),
            P.SourceMatch(path: "/p/b/res/layout/other.xml", line: 8, preview: #"android:id="@+id/searchIv""#),
            P.SourceMatch(path: "/p/b/res/layout/other.xml", line: 20, preview: #"app:layout_constraintTop_toBottomOf="@id/searchIv""#),
            P.SourceMatch(path: "/p/A.kt", line: 3, preview: "binding.searchIv"),
        ]
        let narrowed = P.layoutDeclarations(of: "searchIv", in: matches, sourceLayout: "res/layout/home_top_bar.xml")
        XCTAssertTrue(narrowed.confirmed)
        XCTAssertEqual(narrowed.matches.map(\.line), [31])
        let all = P.layoutDeclarations(of: "searchIv", in: matches, sourceLayout: nil)
        XCTAssertFalse(all.confirmed)
        XCTAssertEqual(all.matches.map(\.line), [31, 8])
        XCTAssertEqual(P.layoutDeclarations(of: "searchIv", in: matches, sourceLayout: "res/layout/missing.xml").matches.count, 2)
    }
}
