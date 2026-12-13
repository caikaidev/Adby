import XCTest
@testable import AdbyCore

final class PageInspectionTests: XCTestCase {
    typealias P = PageInspection

    func testRectParse() {
        XCTAssertEqual(P.Rect.parse("[56,169][839,260]"), P.Rect(x: 56, y: 169, width: 783, height: 91))
        XCTAssertNil(P.Rect.parse(""))
    }

    func testAndroidCLILayoutAndHitTest() throws {
        let json = """
        [{"window-title":"","type":"SYSTEM","layer":2,"bounds":"[0,0][1080,89]","content":[
           {"class":"android.widget.FrameLayout","bounds":"[0,0][1080,89]"}]},
         {"window-title":"Demo","type":"APPLICATION","active":true,"layer":0,"bounds":"[0,0][1080,2340]","content":[
           {"class":"android.widget.FrameLayout","bounds":"[0,0][1080,2340]","children":[
             {"class":"android.widget.LinearLayout","resource-id":"com.demo:id/top_bar","bounds":"[0,0][1080,247]","children":[
               {"class":"android.widget.TextView","resource-id":"com.demo:id/tv_title","text":"设置","bounds":"[56,40][839,200]"},
               {"class":"android.view.View","resource-id":"com.demo:id/gone","hidden":true}
             ]}
           ]}
         ]}]
        """
        let snapshot = try P.parseAndroidCLILayout(Data(json.utf8))
        XCTAssertEqual(snapshot.windows.count, 2)
        XCTAssertEqual(snapshot.nodes(applicationOnly: true).count, 4)

        let title = snapshot.hitTest(x: 100, y: 60, applicationOnly: true)
        XCTAssertEqual(title?.idName, "tv_title")
        XCTAssertEqual(title?.text, "设置")
        XCTAssertEqual(title?.parent?.idName, "top_bar")
        XCTAssertEqual(title?.ancestry.map(\.simpleClassName), ["FrameLayout", "LinearLayout", "TextView"])
        // The status bar window is on top when system windows are included.
        XCTAssertEqual(snapshot.hitTest(x: 100, y: 60, applicationOnly: false)?.className, "android.widget.FrameLayout")
        XCTAssertEqual(snapshot.hitTest(x: 100, y: 500, applicationOnly: true)?.simpleClassName, "FrameLayout")
        XCTAssertFalse(snapshot.nodes(applicationOnly: true).first { $0.idName == "gone" }!.isVisible)
    }

    func testUIAutomatorDumpWithTrailingStatus() throws {
        let text = """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0"><node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="com.demo" bounds="[0,0][1080,2340]"><node index="0" text="OK" resource-id="com.demo:id/btn_ok" class="android.widget.Button" package="com.demo" bounds="[959,1284][1060,1391]" /></node></hierarchy>UI hierchary dumped to: /dev/tty
        """
        let snapshot = try P.parseUIAutomatorDump(text)
        let node = snapshot.hitTest(x: 1000, y: 1300, applicationOnly: true)
        XCTAssertEqual(node?.idName, "btn_ok")
        XCTAssertEqual(node?.bounds?.width, 101)
        XCTAssertThrowsError(try P.parseUIAutomatorDump("Killed"))
    }

    func testComposeCapturePrefersSeparatelySelectableSemantics() throws {
        let native = try nativeComposeSnapshot()
        XCTAssertTrue(native.hasVisibleComposeHost)
        XCTAssertEqual(native.hitTest(x: 40, y: 90, applicationOnly: true)?.simpleClassName, "AndroidComposeView")

        let accessibility = try composeAccessibilitySnapshot(children: """
        <node class="android.widget.TextView" text="Profile" package="com.demo" bounds="[24,70][120,110]" />
        <node class="android.widget.Button" content-desc="Edit" resource-id="edit_profile" package="com.demo" bounds="[240,70][300,120]" />
        """)
        XCTAssertTrue(native.prefersComposeAccessibility(accessibility, package: "com.demo"))
        XCTAssertEqual(accessibility.hitTest(x: 40, y: 90, applicationOnly: true)?.text, "Profile")
        XCTAssertEqual(accessibility.hitTest(x: 260, y: 90, applicationOnly: true)?.sourceTag, "edit_profile")
    }

    func testComposeCaptureKeepsNativeTreeWithoutFinerAppNodes() throws {
        let native = try nativeComposeSnapshot()
        let accessibility = try composeAccessibilitySnapshot(children: """
        <node class="android.view.View" package="com.demo" bounds="[0,40][320,640]" />
        <node class="android.widget.TextView" package="com.other" bounds="[24,70][120,110]" />
        <node class="android.widget.TextView" package="com.demo" bounds="[24,70][120,110]" visible-to-user="false" />
        <node class="android.widget.TextView" package="com.demo" bounds="[24,8][120,32]" />
        """)
        XCTAssertFalse(native.prefersComposeAccessibility(accessibility, package: "com.demo"))
        XCTAssertFalse(try nativeComposeSnapshot(visible: false).hasVisibleComposeHost)
    }

    func testComposeCaptureUsesCLIApplicationTargetsButNotSystemWindows() throws {
        let native = try nativeComposeSnapshot()
        let contents = """
        [{"class":"android.widget.Button","text":"Edit","bounds":"[240,70][300,120]"}]
        """
        let systemOnly = try P.parseAndroidCLILayout(Data("""
        [{"type":"SYSTEM","content":\(contents)}]
        """.utf8))
        XCTAssertFalse(native.prefersComposeAccessibility(systemOnly, package: "com.demo"))
        let application = try P.parseAndroidCLILayout(Data("""
        [{"type":"APPLICATION","content":\(contents)}]
        """.utf8))
        XCTAssertTrue(native.prefersComposeAccessibility(application, package: "com.demo"))
        XCTAssertFalse(try nativeComposeSnapshot(visible: false).prefersComposeAccessibility(application, package: "com.demo"))
    }

    private func nativeComposeSnapshot(visible: Bool = true) throws -> P.Snapshot {
        let dump = """
        android.widget.FrameLayout@1 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=1,0 layout:getWidth()=3,320 layout:getHeight()=3,640
         androidx.compose.ui.platform.AndroidComposeView@2 layout:getLocationOnScreen_x()=1,0 layout:getLocationOnScreen_y()=2,40 layout:getWidth()=3,320 layout:getHeight()=3,600 getVisibility()=\(visible ? "7,VISIBLE" : "4,GONE")
        DONE.
        """
        return try P.parseViewDumps([("Demo", Data(dump.utf8))], package: "com.demo")
    }

    private func composeAccessibilitySnapshot(children: String) throws -> P.Snapshot {
        try P.parseUIAutomatorDump("""
        <hierarchy><node class="android.widget.FrameLayout" package="com.demo" bounds="[0,0][320,640]">
        \(children)
        </node></hierarchy>
        """)
    }

    func testResumedActivity() {
        let modern = "    topResumedActivity=ActivityRecord{7372225 u0 com.example.chat/com.example.chat.ui.HomeActivity t1944}"
        XCTAssertEqual(P.parseResumedActivity(modern), P.ActivityName(package: "com.example.chat", className: "com.example.chat.ui.HomeActivity"))
        let short = "  mResumedActivity: ActivityRecord{d41b62e u0 com.example.gateway/.MainActivity t1683}"
        XCTAssertEqual(P.parseResumedActivity(short)?.className, "com.example.gateway.MainActivity")
        XCTAssertEqual(P.parseResumedActivity(short)?.simpleName, "MainActivity")
        XCTAssertNil(P.parseResumedActivity("nothing here"))
    }

    func testVisibleFragmentsAndOwner() throws {
        // Shape of AndroidX 1.8 `dumpsys activity top` output, trimmed from a real device.
        let dump = """
        TASK 10258:com.other id=1683 userId=0
          ACTIVITY com.other/.MainActivity 999 pid=1
            Local FragmentActivity 1 State:
              mCreated=true mResumed=true mStopped=false    Active Fragments:
            OtherActivityFragment{0} (u0 tag=x)
                mState=7 mWho=u0 mBackStackNesting=0
                mHidden=false mDetached=false
                mView=android.widget.FrameLayout{a V.E...... ........ 0,0-1080,2000}
        TASK 10259:com.demo id=1684 userId=0
          ACTIVITY com.demo/.ui.HomeActivity a1 pid=1
            Local Activity 41c852f State:
              Active Fragments in 51da401:
                #0: ReportFragment{f5d52a6 #0 androidx.lifecycle.LifecycleDispatcher.report_fragment_tag}
                  mState=5 mIndex=0 mWho=android:fragment:0 mBackStackNesting=0
                  mHidden=false mDetached=false mMenuVisible=true mHasMenu=false
            Local FragmentActivity a1901c1 State:
              mCreated=true mResumed=true mStopped=false    Active Fragments:
            ContactFragment{86ed696} (3239 tag=f2)
                mState=5 mWho=3239 mBackStackNesting=0
                mHidden=false mDetached=false mMenuVisible=false mHasMenu=false
                mView=android.widget.LinearLayout{5e1278f V.E...... ......I. 0,0-1080,1893 #7f0a06b9 app:id/ll_contact_content}
            MyInfoFragment{94712c6} (cc98 id=0x7f0a0663 tag=MY_INFO)
                mState=7 mWho=cc98 mBackStackNesting=0
                mHidden=true mDetached=false mMenuVisible=true mHasMenu=false
                mView=android.widget.RelativeLayout{b2dac4f G.E...... ......ID 0,0-0,0}
            AIContainerFragment{f354767} (10b8 tag=f9)
                mState=7 mWho=10b8 mBackStackNesting=0
                mHidden=false mDetached=false mMenuVisible=true mHasMenu=false
                mParentFragment=Ignored{1} (x)
                mView=android.widget.FrameLayout{2ad47e9 V.E...... ........ 0,0-1080,2093 #7f0a03a2 app:id/fragment_container}
                Child FragmentManager{61af914 in AIContainerFragment{f354767}}}:
                  Active Fragments:
                  AICustomChatFragment{138e870} (f807 id=0x7f0a03a2 tag=AICustomChatFragment)
                      mState=7 mWho=f807 mBackStackNesting=0
                      mHidden=true mDetached=false mMenuVisible=true mHasMenu=false
                      mView=androidx.constraintlayout.widget.ConstraintLayout{3102091 G.E...... ......ID 0,0-1080,1893}
                  AgentChatFragment{d2d5e06} (bba4 id=0x7f0a03a2 tag=AgentChatFragment)
                      mState=7 mWho=bba4 mBackStackNesting=0
                      mHidden=false mDetached=false mMenuVisible=true mHasMenu=false
                      mView=androidx.constraintlayout.widget.ConstraintLayout{f967037 V.E...... ........ 0,0-1080,1190}
                      Child FragmentManager{5c4f303 in AgentChatFragment{d2d5e06}}}:
                        Back Stack Index: 0
                  Added Fragments:
                    #0: AICustomChatFragment{138e870} (f807 id=0x7f0a03a2 tag=AICustomChatFragment)
                    #1: AgentChatFragment{d2d5e06} (bba4 id=0x7f0a03a2 tag=AgentChatFragment)
            Added Fragments:
              #0: ContactFragment{86ed696} (3239 tag=f2)
              #1: AIContainerFragment{f354767} (10b8 tag=f9)
        """
        let activity = P.ActivityName(package: "com.demo", className: "com.demo.ui.HomeActivity")
        let visible = P.parseVisibleFragments(dumpsysTop: dump, activity: activity)
        XCTAssertEqual(visible.map(\.name), ["AIContainerFragment", "AgentChatFragment"])
        XCTAssertEqual(visible.map(\.depth), [0, 1])
        XCTAssertEqual(visible[1].tag, "AgentChatFragment")
        XCTAssertEqual(visible[0].viewIDName, "fragment_container")
        XCTAssertEqual(visible[1].viewHeight, 1190)

        let json = """
        [{"type":"APPLICATION","layer":0,"content":[
          {"class":"android.widget.FrameLayout","resource-id":"com.demo:id/fragment_container","bounds":"[0,247][1080,2340]","children":[
            {"class":"android.view.ViewGroup","bounds":"[0,247][1080,1437]","children":[
              {"class":"android.widget.TextView","resource-id":"com.demo:id/tv_markdown","bounds":"[100,300][800,600]"}]}]},
          {"class":"android.widget.ImageView","resource-id":"com.demo:id/iv_tab","bounds":"[0,0][100,100]"}]}]
        """
        let snapshot = try P.parseAndroidCLILayout(Data(json.utf8))
        let text = try XCTUnwrap(snapshot.hitTest(x: 200, y: 400, applicationOnly: true))
        XCTAssertEqual(P.owningFragment(of: text, in: visible)?.name, "AgentChatFragment")
        let tab = try XCTUnwrap(snapshot.hitTest(x: 10, y: 10, applicationOnly: true))
        XCTAssertNil(P.owningFragment(of: tab, in: visible))
    }
    func testDensityAndDP() {
        XCTAssertEqual(P.parseDensity("Physical density: 450"), 450)
        XCTAssertEqual(P.parseDensity("Physical density: 480\nOverride density: 420"), 420)
        XCTAssertEqual(P.formatDP(P.dp(1080, density: 450)), "384")
        XCTAssertEqual(P.formatDP(P.dp(91, density: 450)), "32.4")
        XCTAssertEqual(P.formatDP(P.dp(48, density: 480)), "16")
    }

    func testColorResourcesAndMatch() {
        let out = """
        /p/res/values/colors.xml:3:    <color name="app_color_text_secondary">#606F80</color>
        /p/res/values/colors.xml:4:  <color name="brand">#FF5A5F</color>
        /p/res/values/colors.xml:5:  <color name="mask">#80000000</color>
        /p/res/values/colors.xml:6:  <color name="short">#FFF</color>
        /p/res/values-night/colors.xml:12:    <color name="oa_empty_tips">@color/app_color_text_secondary</color>
        /p/res/values-night/colors.xml:13:    <color name="dangling">@color/missing</color>
        /p/ui/Theme.kt:9:val Primary = Color(0xFF6650A4)
        """
        let colors = P.parseColorResources(out)
        XCTAssertEqual(colors.count, 7)
        XCTAssertEqual(colors.first { $0.name == "oa_empty_tips" }?.argb, 0xFF606F80)
        XCTAssertEqual(colors.first { $0.name == "oa_empty_tips" }?.qualifier, "values-night")
        XCTAssertNil(colors.first { $0.name == "dangling" }?.argb)
        XCTAssertEqual(colors.first { $0.name == "short" }?.argb, 0xFFFFFFFF)
        XCTAssertEqual(colors.first { $0.name == "Primary" }?.qualifier, "Kotlin")

        let grey = P.matchColor(red: 0x60, green: 0x70, blue: 0x80, in: colors)
        XCTAssertEqual(grey.map(\.resource.name), ["app_color_text_secondary", "oa_empty_tips"])
        XCTAssertEqual(grey.first?.distance, 1)
        XCTAssertTrue(P.matchColor(red: 0, green: 0, blue: 0, in: colors).isEmpty, "translucent colors never match")
        XCTAssertEqual(P.matchColor(red: 0x66, green: 0x50, blue: 0xA4, in: colors).first?.distance, 0)
        XCTAssertEqual(P.parseHexColor("#1A2B"), 0x11AA22BB)
    }

    func testColorGroupsAndModuleLabels() {
        let out = """
        /w/app/feature/ai/impl/src/main/res/values/colors.xml:21:    <color name="chat_input_icon_121213">#121213</color>
        /w/app/feature/chat/impl/src/main/res/values/colors.xml:175:    <color name="chat_input_icon_121213">#121213</color>
        /w/app/feature/chat/impl/src/main/res/values-night/colors.xml:9:    <color name="chat_input_icon_121213">#121213</color>
        /w/uikit/uikit/src/main/res/values/colors.xml:4:    <color name="text_primary">#121213</color>
        /w/uikit/theme/src/main/java/Theme.kt:9:val Ink = Color(0xFF121213)
        """
        let colors = P.parseColorResources(out)
        let matches = P.matchColor(red: 0x12, green: 0x12, blue: 0x13, in: colors)
        let groups = P.groupColorMatches(matches + matches)
        XCTAssertEqual(groups.map(\.displayName).sorted(), ["@color/chat_input_icon_121213", "@color/text_primary", "Ink"])
        XCTAssertEqual(groups.first { $0.displayName == "@color/chat_input_icon_121213" }?.resources.count, 3, "duplicates collapse")

        let roots = ["/w/app", "/w/uikit"]
        XCTAssertEqual(P.moduleName(path: "/w/app/feature/ai/impl/src/main/res/values/colors.xml", roots: roots), "feature/ai/impl")
        XCTAssertEqual(P.moduleName(path: "/w/uikit/uikit/src/main/res/values/colors.xml", roots: roots), "uikit/uikit")
        XCTAssertEqual(P.moduleName(path: "/w/app/src/main/res/values/colors.xml", roots: roots), "app")
        XCTAssertEqual(P.moduleName(path: "/elsewhere/lib/src/main/res/values/c.xml", roots: roots), "lib")

        XCTAssertEqual(P.definitionLabel(module: "feature/chat/impl", qualifier: "values"), "chat/impl")
        XCTAssertEqual(P.definitionLabel(module: "feature/chat/impl", qualifier: "values-night"), "chat/impl · night")
        XCTAssertEqual(P.definitionLabel(module: "uikit/theme", qualifier: "Kotlin"), "uikit/theme · Kotlin")
        XCTAssertEqual(P.definitionLabel(module: "app", qualifier: "values"), "app")
    }

    func testProjectConfigSourceRoots() throws {
        let old = #"{"package":"com.demo","actions":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(ProjectConfig.self, from: Data(old.utf8)).sourceRoots, [])
        let new = #"{"package":"com.demo","actions":[],"sourceRoots":["../lib","/nope/missing"]}"#
        let config = try JSONDecoder().decode(ProjectConfig.self, from: Data(new.utf8))
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("adby-roots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("app"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("lib"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let resolved = config.resolvedSourceRoots(projectRoot: tmp.appendingPathComponent("app").path)
        XCTAssertEqual(resolved.map { URL(fileURLWithPath: $0).lastPathComponent }, ["lib"])
    }
    func testSearchTerms() throws {
        let json = """
        [{"type":"APPLICATION","layer":0,"content":[
          {"class":"android.widget.FrameLayout","resource-id":"android:id/content","bounds":"[0,0][100,100]","children":[
            {"class":"android.widget.TextView","resource-id":"com.demo:id/tv_user_name","text":"昵称","bounds":"[0,0][50,50]"}]}]}]
        """
        let snapshot = try P.parseAndroidCLILayout(Data(json.utf8))
        let text = snapshot.hitTest(x: 10, y: 10, applicationOnly: true)
        let activity = P.ActivityName(package: "com.demo", className: "com.demo.HomeActivity")
        let terms = P.searchTerms(activity: activity, fragments: ["HomeFragment"], node: text, appPackage: "com.demo")
        XCTAssertEqual(terms.map(\.kind), [.activity, .fragment, .viewID, .text])
        XCTAssertTrue(terms[2].patterns.contains("\\.tvUserName\\b"))
        XCTAssertEqual(terms[3].patterns, ["昵称"])
        // System ids never produce a project search.
        let root = snapshot.hitTest(x: 80, y: 80, applicationOnly: true)
        XCTAssertEqual(P.searchTerms(activity: nil, fragments: [], node: root, appPackage: "com.demo").count, 0)
        XCTAssertEqual(P.camelCase("tv_user_name"), "tvUserName")
    }

    func testSearchKindStoredValues() {
        Localization.shared.use(.english)
        XCTAssertEqual(P.SearchKind.text.rawValue, "Text")
        XCTAssertEqual(P.SearchKind(stored: "Text"), .text)
        // Sessions saved before localization stored the Chinese raw value.
        XCTAssertEqual(P.SearchKind(stored: "\u{6587}\u{5B57}"), .text)
        XCTAssertEqual(P.SearchKind(stored: "View ID"), .viewID)
        XCTAssertNil(P.SearchKind(stored: "Other"))
        XCTAssertEqual(P.SearchKind.label(forStored: "\u{6587}\u{5B57}"), "Text")
        XCTAssertEqual(P.SearchKind.label(forStored: "Activity"), "Activity")
        XCTAssertEqual(P.SearchKind.label(forStored: "custom"), "custom")
    }

    func testParseMatches() {
        let out = "/p/app/src/main/res/layout/a.xml:12:        android:id=\"@+id/tv_title\"\n/p/A.kt:3:class A : B { val x = 1 }\nbad line"
        let matches = P.parseMatches(out, limit: 10)
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches[0].line, 12)
        XCTAssertEqual(matches[1].preview, "class A : B { val x = 1 }")
    }
}
