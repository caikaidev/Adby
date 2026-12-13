import XCTest
@testable import AdbyCore

final class LogcatRuleConditionTests: XCTestCase {
    private func entry(tag: String = "Alpha", message: String = "Alpha") -> LogcatEntry {
        LogcatEntry("2026-11-12 12:00:00.000 42 43 I \(tag): \(message)")
    }

    func testBothFieldsAndAllOperations() throws {
        for field in LogcatRuleCondition.Field.allCases {
            for operation in LogcatRuleCondition.Operation.allCases {
                let negative = [.notEquals, .notContains, .notRegex].contains(operation)
                let condition = LogcatRuleCondition(field: field, operation: operation, value: "Alpha")
                let query = try LogcatQuery.parse(condition.query()).get()
                XCTAssertEqual(query.matches(entry()), !negative, "\(field) \(operation)")
                XCTAssertEqual(query.matches(entry(tag: "Other", message: "Other")), negative)
                let caseMatches = operation != .equals && operation != .notEquals
                XCTAssertEqual(query.matches(entry(tag: "alpha", message: "alpha")), caseMatches != negative)
            }
        }
    }

    func testLiteralEscapingUnicodeAndNewlines() throws {
        for value in ["a\"b\\c() & | -tag:x", "中文🙂👨‍👩‍👧‍👦", "one\ntwo\n🙂", "\\", ""] {
            for field in LogcatRuleCondition.Field.allCases {
                for op in [LogcatRuleCondition.Operation.equals, .contains, .notEquals, .notContains] {
                    let condition = LogcatRuleCondition(field: field, operation: op, value: value)
                    let parsed = try LogcatQuery.parse(condition.query()).get()
                    // Direct matcher input avoids the log-line parser normalizing a
                    // synthetic multiline Tag or trimming an empty Message.
                    let tokens = try LogcatQuery.tokenize(condition.query())
                    guard case .term(let term) = tokens.first else { return XCTFail() }
                    XCTAssertEqual(term.value, value)
                    let expected = op == .equals || op == .contains
                    let predicate = try XCTUnwrap(LogcatQuery.compile(term))
                    _ = parsed
                    if field == .message && !value.isEmpty {
                        XCTAssertEqual(predicate.evaluate(entry(message: value), .init()), expected)
                    }
                }
            }
        }
    }

    func testRegexEscapingAndCaseFlags() throws {
        for pattern in [#"a"b"#, #"a\"b"#, #"a\\"b"#, #"\d+\s+中文🙂"#, #"(?-i)Alpha"#, #"a\\b"#,
                        #"\Qa"b\E"#, #"\Qa\"b\E"#, #"\Q[]"&|\E"#, #"\Qunclosed"quote"#,
                        #"(?x)\Qa " # b\E"#, #"^[\Q"[]\E]+$"#] {
            for field in LogcatRuleCondition.Field.allCases {
                let condition = LogcatRuleCondition(field: field, operation: .regex, value: pattern)
                let direct = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
                let query = try LogcatQuery.parse(condition.query()).get()
                for value in ["a\"b", "a\\\"b", "a\\b", "123 中文🙂", "Alpha", "alpha", "unrelated",
                              "[]\"&|", "unclosed\"quote", "a \" # b", "\"[]", "Q"] {
                    let expected = direct.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)) != nil
                    XCTAssertEqual(query.matches(entry(tag: value, message: value)), expected, "\(pattern) \(value)")
                }
            }
        }
        for op in [LogcatRuleCondition.Operation.regex, .notRegex] {
            XCTAssertThrowsError(try LogcatRuleCondition(field: .tag, operation: op, value: "[").query())
            XCTAssertThrowsError(try LogcatRuleCondition(field: .message, operation: op, value: "\\").query())
        }
    }

    func testEmptyRulesInvalidRulesAndPrecedence() throws {
        let condition = LogcatRuleCondition(field: .message, operation: .contains, value: "yes")
        XCTAssertEqual(try condition.appending(to: " \n", using: .and), try condition.query())
        for original in ["tag:Alpha | tag:Beta & message:no", "(tag:Alpha | tag:Beta) & -message:no",
                         "tag:Alpha tag:Beta level:I", "name:Only"] {
            let old = try LogcatQuery.parse(original).get()
            for combination in LogcatRuleCondition.Combination.allCases {
                let result = try condition.appending(to: original, using: combination)
                XCTAssertEqual(result, "(\(original)) \(combination.rawValue) (\(try condition.query()))")
                let combined = try LogcatQuery.parse(result).get()
                for tag in ["Alpha", "Beta", "Gamma"] {
                    for message in ["yes", "no", "yes no", "other"] {
                        let e = entry(tag: tag, message: message)
                        let lhs = old.matches(e), rhs = message.contains("yes")
                        XCTAssertEqual(combined.matches(e), combination == .and ? lhs && rhs : lhs || rhs)
                    }
                }
            }
        }
        for original in ["tag:", "tag~:[", "tag:a |", "(tag:a"] {
            XCTAssertThrowsError(try condition.appending(to: original, using: .and))
        }
    }
}
