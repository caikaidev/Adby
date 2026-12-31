import XCTest
@testable import AdbyCore

final class ComposeNavigationTests: XCTestCase {
    typealias P = PageInspection

    // The accessibility window uses the app label. JDWP uses Activity names
    // and retains stopped windows with identical screen bounds.
    func testComposeAndMixedCapturesAcrossActivityChanges() throws {
        let package = "com.example.demo"
        let accessibility = try P.parseAndroidCLILayout(Data("""
        [{"window-title":"Demo","content":[{"bounds":"[0,0][320,640]","children":[
          {"class":"android.view.View","content-desc":"Card","bounds":"[20,100][300,400]","children":[
            {"content-desc":"Icon","bounds":"[40,120][64,144]"},
            {"content-desc":"Button","bounds":"[80,120][128,168]","clickable":true},
            {"content-desc":"Marker","bounds":"[256,120][280,144]"},
            {"content-desc":"Stack A","bounds":"[40,184][120,216]"},
            {"content-desc":"Stack B","bounds":"[40,232][136,264]"}
          ]}
        ]}]}]
        """.utf8))

        let pure = try P.parseViewDumps([("ComposeActivity", dump(mixed: false)),
                                         ("MixedActivity", dump(mixed: true, hidden: true))], package: package)
        XCTAssertEqual(P.Snapshot.classifyPage(native: pure, accessibility: accessibility, package: package),
                       .composeSemantics)

        let native = try P.parseViewDumps([("ComposeActivity", dump(mixed: false, hidden: true)),
                                          ("MixedActivity", dump(mixed: true, hidden: true)),
                                          ("MixedActivity", dump(mixed: true))], package: package)
        XCTAssertEqual(P.Snapshot.classifyPage(native: native, accessibility: accessibility, package: package),
                       .mixed)
        let merged = native.mergingComposeSemantics(accessibility, package: package)
        XCTAssertEqual(merged.windows.count, 3)
        XCTAssertTrue(merged.windows.dropLast().allSatisfy { window in
            window.allNodes.allSatisfy { !$0.isVisible && $0.boundsKind != .accessibility }
        })
        let nodes = try XCTUnwrap(merged.windows.last).allNodes
        let host = try XCTUnwrap(nodes.first { $0.idName == "compose_host" })
        let labels = nodes.filter { $0.simpleClassName == "TextView" }
        XCTAssertEqual(labels.map(\.text), ["Before", "After"])
        let targets = nodes.filter { $0.boundsKind == .accessibility }
        XCTAssertEqual(targets.map(\.contentDescription), ["Card", "Icon", "Button", "Marker", "Stack A", "Stack B"])
        for node in targets {
            XCTAssertTrue(node.ancestry.contains { $0 === host }, node.contentDescription)
        }
        for node in targets + labels + [host] {
            let rect = try XCTUnwrap(node.bounds)
            let hits = merged.candidates(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2, applicationOnly: true)
            XCTAssertTrue(hits.contains { $0 === node }, node.contentDescription)
        }
    }

    private func dump(mixed: Bool, hidden: Bool = false) -> Data {
        func frame(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> String {
            zip(["getLocationOnScreen_x", "getLocationOnScreen_y", "getWidth", "getHeight"], [x, y, width, height])
                .map { "layout:\($0)()=\(String($1).count),\($1)" }.joined(separator: " ")
        }
        let card = frame(20, 100, 280, 300)
        let content = mixed ? """
         android.widget.TextView@4 text:mText=6,Before \(frame(20, 52, 280, 32))
         androidx.compose.ui.platform.ComposeView@5 mID=15,id/compose_host \(card)
          androidx.compose.ui.platform.AndroidComposeView@6 \(card)
         android.widget.TextView@7 text:mText=5,After \(frame(20, 416, 280, 32))
        """ : """
         androidx.compose.ui.platform.AndroidComposeView@5 \(frame(0, 40, 320, 560))
        """
        return Data("""
        com.android.internal.policy.DecorView@1 getVisibility()=\(hidden ? "4,GONE" : "7,VISIBLE") \(frame(0, 0, 320, 640))
         android.view.View@2 mID=22,id/statusBarBackground \(frame(0, 0, 320, 40))
         android.view.View@3 mID=26,id/navigationBarBackground \(frame(0, 600, 320, 40))
        \(content)
        DONE.
        """.utf8)
    }
}
