import XCTest
@testable import AdbyCore

final class DesignReviewTests: XCTestCase {
    typealias P = PageInspection
    typealias R = DesignReview

    override func setUp() {
        super.setUp()
        Localization.shared.use(.english)
    }

    private func props(_ pairs: [(String, String)]) -> String {
        pairs.map { "\($0.0)=\($0.1.utf16.count),\($0.1)" }.joined(separator: " ")
    }

    private func view(_ depth: Int, _ head: String, x: Int, y: Int, w: Int, h: Int, _ extra: [(String, String)] = []) -> String {
        String(repeating: " ", count: depth) + head + " " + props([
            ("layout:getLocationOnScreen_x()", String(x)), ("layout:getLocationOnScreen_y()", String(y)),
            ("layout:getWidth()", String(w)), ("layout:getHeight()", String(h)),
        ] + extra) + " \n"
    }

    /// 1080×2340 at 480 dpi (1dp = 3px).
    private func snapshot(titleX: Int = 45) throws -> P.Snapshot {
        let dump = view(0, "com.android.internal.policy.DecorView@1", x: 0, y: 0, w: 1080, h: 2340)
            + view(1, "android.widget.LinearLayout@2", x: 0, y: 100, w: 1080, h: 600, [("mID", "id/top_bar")])
            + view(2, "android.widget.TextView@3", x: titleX, y: 145, w: 300, h: 60, [
                ("mID", "id/tv_title"), ("text:mText", "Settings"),
                ("text:getTextSize()", "39.0"), ("text:getScaledTextSize()", "13.0"),
                ("text:mCurTextColor", "-16777216"), ("text:getTypefaceStyle()", "BOLD"),
                ("layout:layout_width", "WRAP_CONTENT"), ("layout:layout_height", "60"),
                ("layout:layout_leftMargin", "45"), ("layout:layout_topMargin", "45"),
                ("layout:layout_rightMargin", "0"), ("layout:layout_bottomMargin", "0"),
            ])
            + view(2, "android.widget.TextView@4", x: 45, y: 300, w: 300, h: 60, [("text:mText", "Notifications")])
            + view(1, "androidx.compose.ui.platform.ComposeView@5", x: 0, y: 800, w: 1080, h: 1000, [("mID", "id/compose")])
            + view(2, "android.view.View@6", x: 60, y: 900, w: 200, h: 80, [("accessibility:getContentDescription()", "Avatar")])
            + "DONE.\n"
        return try P.parseViewDumps([("com.demo/com.demo.SettingsActivity/android.view.ViewRootImpl@1", Data(dump.utf8))], package: "com.demo")
    }

    private func node(_ s: P.Snapshot, _ id: String) -> P.Node {
        s.nodes(applicationOnly: true).first { $0.idName == id }!
    }

    /// Noon UTC, so the local calendar day is the same in most time zones.
    private let fixedDate = Date(timeIntervalSince1970: 1_793_966_400)

    private func session(_ s: P.Snapshot) -> R.Session {
        let title = node(s, "tv_title")
        let locator = R.Locator(node: title, fragment: "SettingsFragment",
                                sources: [R.SourceHit(kind: "View ID", path: "app/src/main/res/layout/fragment_settings.xml",
                                                      line: 12, preview: #"android:id="@+id/tv_title""#)])
        let actual = R.actualProperties(of: title, density: 480, textColorResources: ["@color/black"])
        let first = R.Annotation(id: "A1", category: .typography, severity: .major, comment: "Title is too small",
                                 expected: "14sp", focus: "textSize", actual: actual,
                                 target: R.Target(kind: .node, locator: locator, bounds: title.bounds!),
                                 crop: R.cropRect(for: title.bounds!, screenWidth: 1080, screenHeight: 2340), createdAt: fixedDate)
        let region = P.Rect(x: 50, y: 880, width: 300, height: 120)
        let compose = R.container(of: region, in: s.nodes(applicationOnly: true))!
        let second = R.Annotation(id: "A2", category: .image, severity: .minor, comment: "Avatar corner radius should be 8dp\nRemove the border",
                                  target: R.Target(kind: .region, locator: R.Locator(node: compose, fragment: nil), bounds: region,
                                                   regionTexts: R.texts(in: region, nodes: s.nodes(applicationOnly: true))),
                                  crop: R.cropRect(for: region, screenWidth: 1080, screenHeight: 2340), createdAt: fixedDate)
        var session = R.Session(id: "S1", title: "Settings Page", project: "/work/demo", device: "emulator-5554", createdAt: fixedDate)
        session.pages = [R.Page(id: "P1", activity: "com.demo.SettingsActivity", package: "com.demo", fragments: ["SettingsFragment"],
                                density: 480, screenWidth: 1080, screenHeight: 2340, screenshot: "P1.png", layoutSource: "JDWP View Tree",
                                capturedAt: fixedDate,
                                sources: [R.SourceHit(kind: "Activity", path: "app/src/main/java/com/demo/SettingsActivity.kt", line: 8, preview: "class SettingsActivity")])]
        session.add(first, toPage: "P1")
        session.add(second, toPage: "P1")
        return session
    }

    func testLocatorFromNode() throws {
        let s = try snapshot()
        let l = R.Locator(node: node(s, "tv_title"), fragment: "SettingsFragment")
        XCTAssertEqual(l.resourceID, "com.demo:id/tv_title")
        XCTAssertEqual(l.ancestry, ["DecorView", "LinearLayout#top_bar", "TextView#tv_title"])
        XCTAssertEqual(l.displayName, "TextView#tv_title")
        let unnamed = s.nodes(applicationOnly: true).first { $0.text == "Notifications" }!
        XCTAssertEqual(R.Locator(node: unnamed, fragment: nil).displayName, "TextView \"Notifications\"")
    }

    func testActualProperties() throws {
        let s = try snapshot()
        defer { withExtendedLifetime(s) {} } // Parent links are weak, including in optimized builds.
        let actual = R.actualProperties(of: node(s, "tv_title"), density: 480, textColorResources: ["@color/black", "@color/text_primary"])
        let byKey = Dictionary(uniqueKeysWithValues: actual.map { ($0.key, $0.value) })
        XCTAssertEqual(byKey["size"], "100 × 20 dp (300 × 60 px)")
        XCTAssertEqual(byKey["parentInset"], "L 15 T 15 R 245 B 165 dp")
        XCTAssertEqual(byKey["layoutParams"], "wrap_content × 20dp")
        XCTAssertEqual(byKey["margin"], "L 15 T 15 R 0 B 0 dp")
        XCTAssertEqual(byKey["textSize"], "13sp · BOLD")
        XCTAssertEqual(byKey["textColor"], "#000000 (@color/black, @color/text_primary)")
        XCTAssertEqual(byKey["text"], "Settings")
        XCTAssertNil(byKey["padding"])
    }

    func testSessionNumberingAcrossPages() throws {
        var session = try self.session(snapshot())
        XCTAssertEqual(session.pages[0].annotations.map(\.number), [1, 2])
        var page2 = session.pages[0]
        page2.id = "P2"
        page2.annotations = []
        session.pages.append(page2)
        let extra = R.Annotation(id: "A3", category: .copy, severity: .blocker, comment: "Typo",
                                 target: R.Target(kind: .region, locator: nil, bounds: P.Rect(x: 0, y: 0, width: 10, height: 10)),
                                 crop: P.Rect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertTrue(session.add(extra, toPage: "P2"))
        XCTAssertFalse(session.add(extra, toPage: "missing"))
        XCTAssertEqual(session.annotation("A3")?.number, 3)
        session.move("A2", by: -1)
        XCTAssertEqual(session.pages[0].annotations.map(\.id), ["A2", "A1"])
        XCTAssertEqual(session.annotation("A1")?.number, 2)
        session.move("A2", by: -1)
        XCTAssertEqual(session.pages[0].annotations.map(\.id), ["A2", "A1"], "already first")
        session.remove("A2")
        XCTAssertEqual(session.annotation("A1")?.number, 1)
        XCTAssertEqual(session.annotation("A3")?.number, 2)
        session.removePage("P1")
        XCTAssertEqual(session.annotation("A3")?.number, 1)
        XCTAssertEqual(session.annotationCount, 1)
    }

    func testAcceptanceCriteria() throws {
        let session = try self.session(snapshot())
        let a = session.pages[0].annotations
        XCTAssertEqual(a[0].acceptance, "Text Size = 14sp")
        XCTAssertEqual(a[0].title, "#1 [Major][Text Size] TextView#tv_title")
        XCTAssertEqual(a[1].acceptance, "The issue in the description no longer appears in a new screenshot")
        var b = a[1]
        b.expected = "8dp corner radius"
        XCTAssertEqual(b.acceptance, "Matches expected: 8dp corner radius")
        b.focus = "size"
        b.actual = [R.Property(key: "size", label: "Width × Height", value: "10 × 10 dp")]
        b.expected = ""
        XCTAssertEqual(b.acceptance, "Width × Height is no longer 10 × 10 dp, and the issue in the description is resolved")
    }

    func testLabelsFollowLanguage() throws {
        defer { Localization.shared.use(.english) }
        let session = try self.session(snapshot())
        Localization.shared.use(.simplifiedChinese)
        let a = session.pages[0].annotations
        XCTAssertEqual(a[0].title, "#1 [重要][字号] TextView#tv_title")
        XCTAssertEqual(R.Status.fixed.label, "已修复待复验")
        let markdown = R.markdown(session)
        XCTAssertTrue(markdown.hasPrefix("# 视觉走查：Settings Page\n\n> 给 Agent 的说明\n"))
        XCTAssertTrue(markdown.contains("**如何验收**"))
        XCTAssertFalse(markdown.contains("回写"))
        Localization.shared.use(.english)
        XCTAssertEqual(R.Status.fixed.label, "Fixed (Needs Verification)")
    }

    func testRegionTargetsComposeContent() throws {
        let s = try snapshot()
        let region = R.region(from: (350, 1000), to: (50, 880), screenWidth: 1080, screenHeight: 2340)
        XCTAssertEqual(region, P.Rect(x: 50, y: 880, width: 300, height: 120))
        XCTAssertEqual(R.container(of: region, in: s.nodes(applicationOnly: true))?.idName, "compose")
        XCTAssertEqual(R.texts(in: region, nodes: s.nodes(applicationOnly: true)), ["Avatar"])
        XCTAssertEqual(R.region(from: (-20, -5), to: (2000, 30), screenWidth: 1080, screenHeight: 2340),
                       P.Rect(x: 0, y: 0, width: 1080, height: 30))
    }

    func testCropAndPinGeometry() {
        XCTAssertEqual(R.cropRect(for: P.Rect(x: 45, y: 145, width: 300, height: 60), screenWidth: 1080, screenHeight: 2340),
                       P.Rect(x: 0, y: 25, width: 465, height: 300))
        XCTAssertEqual(R.cropRect(for: P.Rect(x: 45, y: 145, width: 300, height: 60), screenWidth: 1080, screenHeight: 2340, minMargin: 48),
                       P.Rect(x: 0, y: 97, width: 420, height: 156))
        // Large targets get a quarter of their size; the screen clamps it.
        XCTAssertEqual(R.cropRect(for: P.Rect(x: 0, y: 2000, width: 1080, height: 340), screenWidth: 1080, screenHeight: 2340),
                       P.Rect(x: 0, y: 1880, width: 1080, height: 460))
        XCTAssertTrue(R.pinCenter(for: P.Rect(x: 0, y: 0, width: 10, height: 10), radius: 30, screenWidth: 1080, screenHeight: 2340) == (30, 30))
        XCTAssertTrue(R.pinCenter(for: P.Rect(x: 500, y: 600, width: 10, height: 10), radius: 30, screenWidth: 1080, screenHeight: 2340) == (500, 600))
        XCTAssertTrue(R.pinCenter(for: P.Rect(x: 1079, y: 2339, width: 1, height: 1), radius: 30, screenWidth: 1080, screenHeight: 2340) == (1050, 2310))
        XCTAssertEqual(R.union(P.Rect(x: 10, y: 10, width: 10, height: 10), P.Rect(x: 50, y: 0, width: 5, height: 5)),
                       P.Rect(x: 10, y: 0, width: 45, height: 20))
    }

    func testBestMatchFindsViewInLaterCapture() throws {
        let before = try snapshot()
        let locator = R.Locator(node: node(before, "tv_title"), fragment: nil)
        // After the fix the title moved 6 px; it is still found by id.
        let after = try snapshot(titleX: 51)
        let found = R.bestMatch(for: locator, bounds: node(before, "tv_title").bounds, in: after.nodes(applicationOnly: true))
        XCTAssertEqual(found?.idName, "tv_title")
        XCTAssertEqual(found?.bounds?.x, 51)
        // No id: falls back to text.
        let plain = R.Locator(node: after.nodes(applicationOnly: true).first { $0.text == "Notifications" }!, fragment: nil)
        XCTAssertEqual(R.bestMatch(for: plain, bounds: nil, in: after.nodes(applicationOnly: true))?.text, "Notifications")
        var missing = locator
        missing.resourceID = "com.demo:id/gone"
        XCTAssertNil(R.bestMatch(for: missing, bounds: nil, in: after.nodes(applicationOnly: true)))
    }

    func testMarkdownExport() throws {
        var session = try self.session(snapshot())
        session.pages[0].annotations[0].status = .fixed
        session.pages[0].annotations[0].agentNote = "Old verification note"
        let md = R.markdown(session, options: R.ExportOptions(imageBase: "images", generatedAt: fixedDate))
        XCTAssertTrue(md.hasPrefix("# Design Review: Settings Page\n\n> Instructions for the agent\n"))
        XCTAssertTrue(md.contains("**How to verify**"))
        XCTAssertFalse(md.contains("write back"))
        XCTAssertFalse(md.contains("- Status:"))
        XCTAssertFalse(md.contains("Old verification note"))
        XCTAssertTrue(md.contains("- Density: 480 dpi (1dp = 3 px)"))
        XCTAssertTrue(md.contains("- Workspace: `/work/demo` (source paths are relative to this folder)"))
        XCTAssertTrue(md.contains("- Structured data: `review.json` in the same folder (schema `\(R.schema)`)"))
        XCTAssertTrue(md.contains("## Page 1: SettingsActivity / SettingsFragment"))
        XCTAssertTrue(md.contains("- Screenshot: 1080 × 2340 px, 480 dpi, captured "))
        XCTAssertTrue(md.contains(", layout from JDWP View Tree"))
        XCTAssertTrue(md.contains("- Activity definition: `app/src/main/java/com/demo/SettingsActivity.kt:8`"))
        XCTAssertTrue(md.contains("![Page 1](images/page-1.png)"))
        let block = R.annotationMarkdown(session.pages[0].annotations[0], options: R.ExportOptions()).joined(separator: "\n")
        XCTAssertEqual(block, """
        ### #1 [Major][Text Size] TextView#tv_title

        - Locate:
          - View: `android.widget.TextView`
          - id: `com.demo:id/tv_title`
          - Text: `Settings`
          - Owning Fragment: `SettingsFragment`
          - Ancestry: `DecorView > LinearLayout#top_bar > TextView#tv_title`
          - Source candidates:
            - `app/src/main/res/layout/fragment_settings.xml:12` View ID: `android:id="@+id/tv_title"`
          - bounds: `[45,145][345,205]` px
        - Actual:
          - Width × Height: 100 × 20 dp (300 × 60 px)
          - Position: x 15 y 48.3 dp
          - Inset in Parent: L 15 T 15 R 245 B 165 dp
          - Layout Params: wrap_content × 20dp
          - Margin: L 15 T 15 R 0 B 0 dp
          - Text: Settings
          - **Text Size**: 13sp · BOLD
          - Text Color: #000000 (@color/black)
        - Expected: Text Size = 14sp
        - Description: Title is too small
        - Acceptance criteria: Text Size = 14sp

        ![#1](images/ann-1.png)
        """)
        XCTAssertTrue(md.contains("### #2 [Minor][Icons & Images] Region 300×120 px · in ComposeView#compose"))
        XCTAssertTrue(md.contains("  - Container: `androidx.compose.ui.platform.ComposeView`"))
        XCTAssertTrue(md.contains("  - Texts in region: `Avatar`"))
        XCTAssertTrue(md.contains("- Description: Avatar corner radius should be 8dp\n  Remove the border"))
        // Clipboard export links to the absolute session folder; spaces are escaped.
        let clip = R.markdown(session, options: R.ExportOptions(imageBase: "/Users/me/Application Support/R/S1/images"))
        XCTAssertTrue(clip.contains("![#2](/Users/me/Application%20Support/R/S1/images/ann-2.png)"))
        let local = R.markdown(session, options: R.ExportOptions(dataPath: "/Users/me/R/S1/session.json"))
        XCTAssertTrue(local.contains("- Structured data: `/Users/me/R/S1/session.json` (schema `\(R.schema)`)"))
    }

    func testJSONExportAndRoundTrip() throws {
        let session = try self.session(snapshot())
        let data = try R.exportJSON(session, options: R.ExportOptions(generatedAt: fixedDate))
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(json["schema"] as? String, R.schema)
        XCTAssertNotNil(json["instructions"] as? String)
        let page = (json["pages"] as! [[String: Any]])[0]
        XCTAssertEqual(page["image"] as? String, "images/page-1.png")
        let ann = (page["annotations"] as! [[String: Any]])[0]
        XCTAssertEqual(ann["id"] as? String, "A1")
        XCTAssertEqual(ann["image"] as? String, "images/ann-1.png")
        XCTAssertEqual(ann["acceptance"] as? String, "Text Size = 14sp")
        XCTAssertEqual(ann["status"] as? String, "pending")
        XCTAssertEqual(ann["createdAt"] as? String, "2026-11-06T12:00:00Z")

        // Previously exported status and notes remain readable.
        var text = String(decoding: data, as: UTF8.self)
        text = text.replacingOccurrences(of: #""agentNote" : "","#, with: #""agentNote" : "Changed to 14sp","#)
        text = text.replacingOccurrences(of: #""status" : "pending""#, with: #""status" : "fixed""#)
        let back = try R.decodeSession(Data(text.utf8))
        XCTAssertEqual(back.pages[0].annotations.map(\.status), [.fixed, .fixed])
        XCTAssertEqual(back.pages[0].annotations[0].agentNote, "Changed to 14sp")

        let saved = try R.decodeSession(R.encoder().encode(session))
        XCTAssertEqual(saved, session)
        // Unknown statuses from hand edits fall back to pending instead of failing the file.
        let odd = String(decoding: try R.encoder().encode(session), as: UTF8.self)
            .replacingOccurrences(of: #""status" : "pending""#, with: #""status" : "doing""#)
        XCTAssertEqual(try R.decodeSession(Data(odd.utf8)).pages[0].annotations[0].status, .pending)
    }

    func testTargetBoundsProvenanceRoundTripsAndLegacyDecodesUnknown() throws {
        let target = R.Target(kind: .node, locator: nil, bounds: .init(x: 10, y: 20, width: 30, height: 40),
                              boundsKind: .visualEstimate, boundsCompleteness: .unknown, captureID: "cap-1")
        let data = try R.encoder().encode(target)
        let back = try R.decoder().decode(R.Target.self, from: data)
        XCTAssertEqual(back, target)

        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object.removeValue(forKey: "boundsKind")
        object.removeValue(forKey: "boundsCompleteness")
        object.removeValue(forKey: "captureID")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let old = try R.decoder().decode(R.Target.self, from: legacy)
        XCTAssertNil(old.boundsKind)
        XCTAssertNil(old.boundsCompleteness)
        XCTAssertNil(old.captureID)
        XCTAssertEqual(old.bounds, target.bounds)
    }

    func testFolderName() throws {
        var session = R.Session(project: "", device: "")
        XCTAssertEqual(R.folderName(for: session, date: fixedDate), "design-review-20261106-Untitled-Design-Review")
        session.title = " Chat page / Dark: mode "
        XCTAssertEqual(R.folderName(for: session, date: fixedDate), "design-review-20261106-Chat-page-Dark-mode")
        session.title = " 聊天页 / 深色: 模式 "
        XCTAssertEqual(R.folderName(for: session, date: fixedDate), "design-review-20261106-聊天页-深色-模式")
    }
}
