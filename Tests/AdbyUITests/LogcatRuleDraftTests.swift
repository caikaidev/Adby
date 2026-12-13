#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class LogcatRuleDraftTests: XCTestCase {
    func testCancelSaveEnabledStateAndPersistence() throws {
        let suite = "LogcatRuleDraftTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AdbyModel(defaults: defaults, monitorsDevices: false)
        model.logcatRules = .init(isEnabled: false, rules: [
            .init(name: "Existing", query: "tag:Alpha | message:Beta", isEnabled: false)
        ])
        let before = model.logcatRules
        let data = defaults.data(forKey: "adby.logcatRules")
        var draft = LogcatRuleDraft(condition: .init(field: .message, operation: .contains, value: "中文🙂\nvalue"),
                                    append: false, name: "New")
        _ = try draft.preview(in: model.logcatRules)
        draft.name = "Edited draft"
        // Dropping/cancelling a draft never writes to the model or defaults.
        XCTAssertEqual(model.logcatRules, before)
        XCTAssertEqual(defaults.data(forKey: "adby.logcatRules"), data)
        try model.saveLogcatRuleDraft(draft)
        XCTAssertFalse(model.logcatRules.isEnabled)
        XCTAssertTrue(model.logcatRules.rules.last!.isEnabled)
        XCTAssertEqual(model.logcatRules.rules.first, before.rules.first)
        draft.append = true
        draft.targetID = before.rules[0].id
        draft.enableBaseRules = true
        try model.saveLogcatRuleDraft(draft)
        XCTAssertTrue(model.logcatRules.isEnabled)
        XCTAssertFalse(model.logcatRules.rules[0].isEnabled)
        XCTAssertEqual(model.logcatRules.rules[0].query,
                       "(tag:Alpha | message:Beta) & (message:\"中文🙂\nvalue\")")
        let restored = AdbyModel(defaults: defaults, monitorsDevices: false)
        XCTAssertEqual(restored.logcatRules, model.logcatRules)
        let decoded = try JSONDecoder().decode(LogcatRuleSet.self, from: XCTUnwrap(defaults.data(forKey: "adby.logcatRules")))
        XCTAssertEqual(decoded, model.logcatRules)
    }

    func testAppendResolvesCurrentIDAndRejectsInvalidOrRemovedRuleAtomically() throws {
        let first = LogcatRule(name: "First", query: "tag:old", isEnabled: true)
        let second = LogcatRule(name: "Second", query: "", isEnabled: false)
        var set = LogcatRuleSet(isEnabled: false, rules: [second, first])
        var draft = LogcatRuleDraft(condition: .init(field: .tag, operation: .equals, value: "New"),
                                    append: true, targetID: first.id, name: "")
        set.rules[1].query = "tag:updated"
        let result = try draft.savedRules(from: set)
        XCTAssertEqual(result.rules[0], second)
        XCTAssertEqual(result.rules[1].query, "(tag:updated) & (tag=:\"New\")")
        XCTAssertTrue(result.rules[1].isEnabled)
        XCTAssertFalse(result.isEnabled)
        for invalid in ["tag:", "tag~:[", "(tag:x"] {
            set.rules[1].query = invalid
            let before = set
            XCTAssertThrowsError(try draft.savedRules(from: set))
            XCTAssertEqual(set, before)
        }
        draft.targetID = second.id
        XCTAssertEqual(try draft.savedRules(from: set).rules[0].query, "tag=:\"New\"")
        draft.targetID = UUID()
        XCTAssertThrowsError(try draft.savedRules(from: set))
    }
}
#endif
