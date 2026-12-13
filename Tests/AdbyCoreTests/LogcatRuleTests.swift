import XCTest
@testable import AdbyCore

final class LogcatRuleTests: XCTestCase {
    private let entries: [LogcatEntry] = [
        LogcatEntry("11-09 14:35:00.100  u0_a234  1234  5678 D OkHttp  : --> GET https://api.example.com/user"),
        LogcatEntry("11-09 14:35:00.200  u0_a234  1234  5678 I Retrofit: response 200 OK"),
        LogcatEntry("11-09 14:35:01.000  1000  800  801 W chatty  : uid=1000 expire 3 lines"),
        LogcatEntry("11-09 14:35:01.500  1000  800  801 D HwBinder: transact code 7"),
        LogcatEntry("11-09 14:35:02.000  u0_a234  1234  1234 E AndroidRuntime: FATAL EXCEPTION: main"),
    ]

    private func hits(_ set: LogcatRuleSet, custom: String = "") throws -> [Int] {
        let compiled = set.compile()
        let query = try LogcatQuery.parse(custom).get()
        return entries.indices.filter {
            compiled.matches(entries[$0]) && (query.isEmpty || query.matches(entries[$0]))
        }
    }

    func testEnabledRulesStackWithEachOtherAndCustomQuery() throws {
        let set = LogcatRuleSet(isEnabled: true, rules: [
            LogcatRule(name: "no chatty", query: "-tag:chatty", isEnabled: true),
            LogcatRule(name: "no binder", query: "-tag~:^Hw", isEnabled: true),
            LogcatRule(name: "errors", query: "level:E", isEnabled: false),
        ])
        XCTAssertEqual(try hits(set), [0, 1, 4])
        XCTAssertEqual(set.compile().activeNames, ["no chatty", "no binder"])
        XCTAssertEqual(try hits(set, custom: "tag:OkHttp | message~:\\d{3}"), [0, 1])
        XCTAssertEqual(try hits(set, custom: "level:W"), [4])
    }

    func testMasterSwitchAndDisabledRulesDoNotFilter() throws {
        var set = LogcatRuleSet(isEnabled: false, rules: [
            LogcatRule(name: "no chatty", query: "-tag:chatty", isEnabled: true),
        ])
        XCTAssertEqual(try hits(set), [0, 1, 2, 3, 4])
        XCTAssertTrue(set.compile().activeNames.isEmpty)
        set.isEnabled = true
        set.rules[0].isEnabled = false
        XCTAssertEqual(try hits(set), [0, 1, 2, 3, 4])
    }

    func testInvalidRuleIsSkippedAndReported() throws {
        let bad = LogcatRule(name: "bad", query: "tag~:(open", isEnabled: false)
        let set = LogcatRuleSet(isEnabled: true, rules: [
            bad,
            LogcatRule(name: "no chatty", query: "-tag:chatty", isEnabled: true),
            LogcatRule(name: "empty", query: "  ", isEnabled: true),
        ])
        let compiled = set.compile()
        XCTAssertNotNil(compiled.errors[bad.id])
        XCTAssertEqual(compiled.errors.count, 1)
        XCTAssertEqual(compiled.activeNames, ["no chatty"])
        XCTAssertEqual(try hits(set), [0, 1, 3, 4])
    }

    func testCodableRoundTripAndSamplesParse() throws {
        let samples = LogcatRuleSet.samples
        let decoded = try JSONDecoder().decode(LogcatRuleSet.self, from: JSONEncoder().encode(samples))
        XCTAssertEqual(decoded, samples)
        XCTAssertTrue(samples.compile().errors.isEmpty)
        var enabled = samples
        for i in enabled.rules.indices where enabled.rules[i].query.hasPrefix("-tag") { enabled.rules[i].isEnabled = true }
        XCTAssertEqual(try hits(enabled), [0, 1, 4])
    }
}
