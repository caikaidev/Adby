import XCTest
@testable import AdbyCore

final class LogcatRuleDisplayNameTests: XCTestCase {
    override func tearDown() { Localization.shared.use(.english) }

    func testSampleNameSavedInChineseFollowsCurrentLanguage() {
        let rule = LogcatRule(name: "屏蔽常见系统噪声", query: "level:W") // l10n-ignore
        Localization.shared.use(.english)
        XCTAssertEqual(rule.displayName, "Hide Common System Noise")
        Localization.shared.use(.simplifiedChinese)
        XCTAssertEqual(LogcatRule(name: "Hide Common System Noise", query: "").displayName, "屏蔽常见系统噪声") // l10n-ignore
    }

    func testCustomAndEmptyNames() {
        XCTAssertEqual(LogcatRule(name: "Mine", query: "tag:A").displayName, "Mine")
        XCTAssertEqual(LogcatRule(name: "", query: "tag:A").displayName, "tag:A")
    }
}
