import XCTest
@testable import AdbyCore

final class LogcatQueryTests: XCTestCase {
    private let now = Calendar.current.date(from: DateComponents(year: 1970, month: 11, day: 9,
                                                                  hour: 14, minute: 35, second: 2))!
    private lazy var lines: [LogcatEntry] = [
        LogcatEntry("11-09 14:35:00.100  u0_a234  1234  5678 D OkHttp  : --> GET https://api.example.com/user",
                    associatedPackage: "com.example.demo", processName: "com.example.demo", capturedAt: now - 30),
        LogcatEntry("11-09 14:35:00.200  u0_a234  1234  5678 I Retrofit: response 200 OK",
                    associatedPackage: "com.example.demo", processName: "com.example.demo", capturedAt: now - 30),
        LogcatEntry("11-09 14:25:01.000  1000  800  801 W chatty  : uid=1000 expire 3 lines", capturedAt: now - 600),
        LogcatEntry("11-09 14:35:02.000  u0_a234  1234  1234 E AndroidRuntime: FATAL EXCEPTION: main",
                    associatedPackage: "com.example.demo", processName: "com.example.demo", capturedAt: now - 5),
        LogcatEntry("11-09 14:35:02.001  u0_a234  1234  1234 E AndroidRuntime: \tat com.example.demo.MainActivity.onCreate(MainActivity.kt:42)",
                    associatedPackage: "com.example.demo", processName: "com.example.demo", capturedAt: now - 5),
        LogcatEntry("--------- beginning of crash", capturedAt: now),
    ]

    private func hits(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> [Int] {
        switch LogcatQuery.parse(text) {
        case .success(let query):
            let context = LogcatQuery.Context(selectedPackage: "com.example.demo", now: now)
            return lines.indices.filter { query.matches(lines[$0], context: context) }
        case .failure(let error):
            XCTFail("\(text): \(error)", file: file, line: line)
            return []
        }
    }

    private func error(_ text: String) -> String? {
        if case .failure(let error) = LogcatQuery.parse(text) { return error.message }
        return nil
    }

    func testHeaderParsingExtractsTagAndMessage() {
        XCTAssertEqual(lines[0].tag, "OkHttp")
        XCTAssertEqual(lines[0].message, "--> GET https://api.example.com/user")
        XCTAssertEqual(lines[3].tag, "AndroidRuntime")
        XCTAssertEqual(lines[3].message, "FATAL EXCEPTION: main")
        XCTAssertEqual(lines[2].pid, 800)
        XCTAssertEqual(lines[2].level, "W")
        XCTAssertNil(lines[5].tag)
        XCTAssertEqual(lines[5].message, lines[5].raw)
        let raw = lines[0].raw as NSString
        XCTAssertEqual(raw.substring(with: lines[0].tagRange!), "OkHttp")
        XCTAssertEqual(raw.substring(with: lines[0].messageRange), lines[0].message)
    }

    func testPlainTextKeepsOldBehaviour() {
        XCTAssertEqual(hits(""), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(hits("fatal exception"), [3])
        XCTAssertEqual(hits("onCreate("), [4])
        XCTAssertEqual(hits("https://api"), [0])
        XCTAssertEqual(hits("\"200 OK\""), [1])
    }

    func testKeysAndOperators() {
        XCTAssertEqual(hits("tag:okhttp"), [0])
        XCTAssertEqual(hits("tag=:OkHttp"), [0])
        XCTAssertEqual(hits("tag=:okhttp"), [])
        XCTAssertEqual(hits("tag~:^(Ok|Retro)"), [0, 1])
        XCTAssertEqual(hits("-tag:chatty"), [0, 1, 3, 4, 5])  // untagged lines are not chatty
        XCTAssertEqual(hits("message~:\\d{3}"), [1, 2])
        XCTAssertEqual(hits("-message~:^\\s*at "), [0, 1, 2, 3, 5])
        XCTAssertEqual(hits("~:GET\\s+https"), [0])
        XCTAssertEqual(hits("pid:800"), [2])
        XCTAssertEqual(hits("level:W"), [2, 3, 4])
        XCTAssertEqual(hits("level:error"), [3, 4])
        XCTAssertEqual(hits("package:mine"), [0, 1, 3, 4])
        XCTAssertEqual(hits("package:example"), [0, 1, 3, 4])
        XCTAssertEqual(hits("process=:com.example.demo level:I"), [1, 3, 4])
        XCTAssertEqual(hits("age:1m"), [0, 1, 3, 4])
        XCTAssertEqual(hits("is:crash"), [3, 4])
        XCTAssertEqual(hits("is:stacktrace"), [4])
    }

    func testImplicitAndExplicitCombination() {
        // Same key ORs, different keys AND.
        XCTAssertEqual(hits("tag:OkHttp tag:Retrofit"), [0, 1])
        XCTAssertEqual(hits("tag:OkHttp tag:Retrofit level:I"), [1])
        // Negated same-key terms AND.
        XCTAssertEqual(hits("-tag:OkHttp -tag:Retrofit package:mine"), [3, 4])
        XCTAssertEqual(hits("tag:chatty | is:crash"), [2, 3, 4])
        XCTAssertEqual(hits("(tag:OkHttp | tag:chatty) & level:W"), [2])
        XCTAssertEqual(hits("level:E & message:FATAL | tag:chatty"), [2, 3])
    }

    func testHalfTypedTermsDoNotFilter() {
        XCTAssertEqual(hits("tag:"), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(hits("level: tag:OkHttp"), [0])
    }

    func testErrors() {
        XCTAssertNotNil(error("tag~:(unclosed"))
        XCTAssertNotNil(error("message~:[a-"))
        XCTAssertNotNil(error("(tag:a"))
        XCTAssertNotNil(error("tag:a)"))
        XCTAssertNotNil(error("tag~:(Ok|Retro))"))
        XCTAssertNotNil(error("level:X"))
        XCTAssertNotNil(error("age:5x"))
        XCTAssertNotNil(error("is:anr"))
        XCTAssertNotNil(error("pid:abc"))
        XCTAssertNotNil(error("tag:a |"))
        XCTAssertNotNil(error("\"open"))
    }

    func testHighlightRanges() throws {
        let query = try LogcatQuery.parse("tag:ok message~:\\d+ -tag:chatty").get()
        let raw = lines[1].raw as NSString
        let ranges = query.highlightRanges(in: lines[1]).map { raw.substring(with: $0) }
        XCTAssertEqual(ranges, ["200"])
        let ok = query.highlightRanges(in: lines[0]).map { (lines[0].raw as NSString).substring(with: $0) }
        XCTAssertEqual(ok, ["Ok"])
        let plain = try LogcatQuery.parse("example").get()
        XCTAssertEqual(plain.highlightRanges(in: lines[0]).count, 1)
    }

    func testNameIsMetadataAndLastValueWins() throws {
        let query = try LogcatQuery.parse("name:first tag:OkHttp name:\"生产 日志\"").get()
        XCTAssertEqual(query.displayName, "生产 日志")
        XCTAssertTrue(query.matches(lines[0]))
        XCTAssertFalse(query.matches(lines[1]))
        XCTAssertTrue(LogcatQuery.keys.contains("name"))

        let nameOnly = try LogcatQuery.parse("name:saved").get()
        XCTAssertTrue(nameOnly.isEmpty)
        XCTAssertTrue(lines.allSatisfy { nameOnly.matches($0) })
    }

    func testParseStateSeparatesIncompleteFromInvalidInput() {
        let incomplete = ["tag:", "level: tag:OkHttp", "tag:a |", "(tag:a", "\"open", "tag:a &"]
        for source in incomplete {
            guard case .incomplete(let error) = LogcatQuery.parseState(source) else {
                return XCTFail("Expected incomplete state for \(source)")
            }
            XCTAssertTrue(error.isIncomplete)
            XCTAssertNil(LogcatQuery.parseState(source).query)
        }
        for source in ["tag~:(unclosed", "message~:[a-", "level:X", "tag:a)"] {
            guard case .error(let error) = LogcatQuery.parseState(source) else {
                return XCTFail("Expected invalid state for \(source)")
            }
            XCTAssertFalse(error.isIncomplete)
        }
        guard case .valid(let query) = LogcatQuery.parseState("tag:OkHttp") else {
            return XCTFail("Expected valid query")
        }
        XCTAssertTrue(query.matches(lines[0]))
    }

    func testUnicodeAndMalformedInput() throws {
        let entry = LogcatEntry("2025-01-02 03:04:05.006 10 20 I 日志: 你好，🌍 café")
        XCTAssertTrue(try LogcatQuery.parse("tag=:日志").get().matches(entry))
        XCTAssertTrue(try LogcatQuery.parse("message:\"你好，🌍\"").get().matches(entry))
        XCTAssertTrue(try LogcatQuery.parse("café").get().matches(entry))
        XCTAssertNotNil(error("message~:\\p{NotAProperty}"))
        XCTAssertNotNil(error("pid:１２"))
    }

    func testThreadIDDeviceTimestampAndAge() throws {
        let explicit = LogcatEntry("2025-01-02 03:04:05.006 101 12 34 W Test: hello",
                                   capturedAt: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(explicit.pid, 12)
        XCTAssertEqual(explicit.tid, 34)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond],
                                                 from: try XCTUnwrap(explicit.deviceTimestamp))
        XCTAssertEqual(components.year, 2025)
        XCTAssertEqual(components.month, 1)
        XCTAssertEqual(components.day, 2)
        XCTAssertEqual(Double(components.nanosecond ?? 0), 6_000_000, accuracy: 100)

        let deviceNow = try XCTUnwrap(explicit.deviceTimestamp)
        let age = try LogcatQuery.parse("age:1s").get()
        XCTAssertTrue(age.matches(explicit, context: .init(now: deviceNow + 0.5)))
        XCTAssertFalse(age.matches(explicit, context: .init(now: deviceNow + 2)))
        XCTAssertFalse(age.matches(LogcatEntry("not a dated row", capturedAt: deviceNow),
                                   context: .init(now: deviceNow)))
        XCTAssertTrue(try LogcatQuery.parse("-age:1s").get().matches(
            LogcatEntry("not a dated row", capturedAt: deviceNow), context: .init(now: deviceNow)))
    }

    func testSystemEventFactory() {
        let timestamp = Date(timeIntervalSince1970: 1234)
        let started = LogcatEntry.systemEvent(.processStarted, processName: "com.example.demo", pid: 42,
                                              uid: 10101, associatedPackage: "com.example.demo",
                                              capturedAt: timestamp, deviceTimestamp: timestamp)
        XCTAssertEqual(started.systemEventKind, .processStarted)
        XCTAssertEqual(started.pid, 42)
        XCTAssertEqual(started.uid, 10101)
        XCTAssertEqual(started.processName, "com.example.demo")
        XCTAssertEqual(started.deviceTimestamp, timestamp)
        XCTAssertTrue(started.raw.hasPrefix("PROCESS STARTED"))
        XCTAssertNil(started.level)

        let ended = LogcatEntry.systemEvent(.processEnded, processName: "com.example.demo")
        XCTAssertEqual(ended.systemEventKind, .processEnded)
    }
}
