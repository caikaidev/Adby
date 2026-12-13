#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class CheckoutScopeTests: XCTestCase {
    func testDisplayPathUsesMostSpecificRoot() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-scope-" + UUID().uuidString, isDirectory: true)
        let project = base.appendingPathComponent("project").path
        let nested = project + "/libs/shared"
        let browser = SourceBrowser()
        browser.configure(roots: [project, nested], scopeLabel: "feature/login")
        XCTAssertEqual(browser.displayPath(for: nested + "/src/Foo.kt"), "src/Foo.kt")
        XCTAssertEqual(browser.displayPath(for: project + "/app/Bar.kt"), "app/Bar.kt")
        XCTAssertEqual(browser.displayPath(for: "/elsewhere/Baz.kt"), "/elsewhere/Baz.kt")
        XCTAssertEqual(browser.scopeLabel, "feature/login")
    }

    func testScopeLabelUpdatesWithoutChangingRoots() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-scope-" + UUID().uuidString, isDirectory: true)
        let browser = SourceBrowser()
        browser.configure(roots: [base.path], scopeLabel: "main")
        browser.configure(roots: [base.path], scopeLabel: "feature/login")
        XCTAssertEqual(browser.scopeLabel, "feature/login")
    }

    func testAgentSessionMismatchOnlyForLinkedCheckout() {
        let project = "/tmp/adby-scope-\(UUID().uuidString)/project"
        let worktree = project + "-feature"
        XCTAssertTrue(ACPConnectionModel.sessionIsOnOtherCheckout(
            active: worktree, activeIsPrimary: false, sessionPath: project))
        XCTAssertFalse(ACPConnectionModel.sessionIsOnOtherCheckout(
            active: project, activeIsPrimary: true, sessionPath: project))
        XCTAssertFalse(ACPConnectionModel.sessionIsOnOtherCheckout(
            active: worktree, activeIsPrimary: false, sessionPath: worktree))
        XCTAssertFalse(ACPConnectionModel.sessionIsOnOtherCheckout(
            active: "", activeIsPrimary: false, sessionPath: project))
        XCTAssertFalse(ACPConnectionModel.sessionIsOnOtherCheckout(
            active: worktree, activeIsPrimary: false, sessionPath: ""))
    }
}
#endif
