import XCTest
@testable import AdbyCore

final class LogcatPipelineTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func raw(pid: Int, level: String = "I", tag: String = "App", message: String = "hello") -> String {
        "2025-01-10 12:00:00.000 \(pid) 999 \(level) \(tag): \(message)"
    }

    func testNonSelectedApplicationIsAttributedAndQueryable() throws {
        let index = LogcatDeviceMetadataIndex(
            processes: [LogcatProcessMetadata(pid: 42, processName: "com.other.app", uid: 10142)],
            packages: [LogcatPackageMetadata(packageName: "com.other.app", uid: 10142)],
            observedAt: start)
        let entry = index.ingest(raw(pid: 42), capturedAt: start + 1)
        XCTAssertEqual(entry.processName, "com.other.app")
        XCTAssertEqual(entry.uid, 10142)
        XCTAssertEqual(entry.associatedPackage, "com.other.app")
        XCTAssertTrue(try LogcatQuery.parse("package=:com.other.app").get().matches(entry))
        XCTAssertTrue(try LogcatQuery.parse("process=:com.other.app").get().matches(entry))
        XCTAssertFalse(try LogcatQuery.parse("package:mine").get().matches(
            entry, context: .init(selectedPackage: "com.selected.app")))
    }

    func testSharedUIDUsesProcessNameAndDoesNotGuess() {
        var index = LogcatDeviceMetadataIndex(processes: [], packages: [
            LogcatPackageMetadata(packageName: "com.one", uid: 10100),
            LogcatPackageMetadata(packageName: "com.two", uid: 10100),
        ], observedAt: start)
        index.updateProcesses([
            LogcatProcessMetadata(pid: 1, processName: "com.one", uid: 10100),
            LogcatProcessMetadata(pid: 2, processName: "com.two:sync", uid: 10100),
            LogcatProcessMetadata(pid: 3, processName: "vendor.unrelated", uid: 10100),
        ], observedAt: start)

        let one = index.ingest(raw(pid: 1), capturedAt: start + 1)
        let two = index.ingest(raw(pid: 2), capturedAt: start + 1)
        let unknown = index.ingest(raw(pid: 3), capturedAt: start + 1)
        XCTAssertEqual(one.associatedPackage, "com.one")
        XCTAssertEqual(two.associatedPackage, "com.two")
        XCTAssertNil(unknown.associatedPackage)
        XCTAssertEqual(unknown.processName, "vendor.unrelated")
        XCTAssertEqual(index.packages(uid: 10100), ["com.one", "com.two"])
    }

    func testPIDReuseAndRestartRetainHistoricalAttribution() throws {
        var index = LogcatDeviceMetadataIndex(processes: [], packages: [
            LogcatPackageMetadata(packageName: "com.old", uid: 10001),
            LogcatPackageMetadata(packageName: "com.new", uid: 10002),
        ], observedAt: start)
        index.recordProcess(.init(pid: 42, processName: "com.old", uid: 10001), observedAt: start)
        let old = index.ingest(raw(pid: 42), capturedAt: start + 1)
        index.recordProcess(.init(pid: 42, processName: "com.new", uid: 10002), observedAt: start + 10)
        let new = index.ingest(raw(pid: 42), capturedAt: start + 11)
        let historical = index.ingest(raw(pid: 42), capturedAt: start + 2)

        XCTAssertEqual(old.associatedPackage, "com.old")
        XCTAssertEqual(new.associatedPackage, "com.new")
        XCTAssertEqual(historical.associatedPackage, "com.old")
        XCTAssertEqual(index.processSnapshots[42]?.count, 2)
        // Refreshing metadata cannot mutate the identity already frozen into `old`.
        XCTAssertEqual(old.processName, "com.old")
        XCTAssertTrue(try LogcatQuery.parse("package:old").get().matches(old))
        XCTAssertFalse(try LogcatQuery.parse("package:new").get().matches(old))
    }

    func testPipelineCombinesAppProcessLevelRulesAndQuery() throws {
        let selected = "com.example"
        let entries = [
            LogcatEntry(raw(pid: 1, level: "W", message: "keep selected"),
                        associatedPackage: selected, processName: selected, capturedAt: start),
            LogcatEntry(raw(pid: 1, level: "E", tag: "Noise", message: "keep but rule rejects"),
                        associatedPackage: selected, processName: selected, capturedAt: start),
            LogcatEntry(raw(pid: 1, level: "D", message: "keep but level rejects"),
                        associatedPackage: selected, processName: selected, capturedAt: start),
            LogcatEntry(raw(pid: 2, level: "E", message: "keep but process rejects"),
                        associatedPackage: selected, processName: selected + ":remote", capturedAt: start),
            LogcatEntry(raw(pid: 3, level: "E", message: "keep but app rejects"),
                        associatedPackage: "com.other", processName: "com.other", capturedAt: start),
        ]
        let rules = LogcatRuleSet(rules: [LogcatRule(name: "noise", query: "-tag:Noise", isEnabled: true)])
        let pipeline = LogcatFilterPipeline(selectedPackage: selected, appOnly: true,
                                            selectedProcessName: selected, minimumLevel: "W",
                                            ruleSet: rules, query: try LogcatQuery.parse("message:keep").get(),
                                            now: start)
        XCTAssertEqual(pipeline.filter(entries).map(\.message), ["keep selected"])

        var withoutAppRestriction = pipeline
        withoutAppRestriction.appOnly = false
        withoutAppRestriction.selectedProcessName = nil
        XCTAssertEqual(withoutAppRestriction.filter(entries).count, 3)
    }

    func testAppOnlyMineAndSelectedPID() throws {
        let selected = LogcatEntry(raw(pid: 7), associatedPackage: "com.selected", processName: "com.selected")
        let other = LogcatEntry(raw(pid: 8), associatedPackage: "com.other", processName: "com.other")
        let pipeline = LogcatFilterPipeline(selectedPackage: "com.selected", appOnly: true,
                                            selectedPID: 7, query: try LogcatQuery.parse("package:mine").get())
        XCTAssertEqual(pipeline.filter([selected, other]).map(\.pid), [7])
    }

    func testPipelineDoesNotApplyPresentationCap() {
        let entries = (0..<605).map {
            LogcatEntry(raw(pid: $0, message: "kept"), associatedPackage: "com.example", processName: "com.example")
        }
        let pipeline = LogcatFilterPipeline(selectedPackage: "com.example", appOnly: true)
        XCTAssertEqual(pipeline.filter(entries).count, 605)
    }

    func testAppOnlyWithoutSelectionPreservesWholeDeviceBehavior() {
        let entries = [LogcatEntry(raw(pid: 1), associatedPackage: "com.one", processName: "com.one"),
                       LogcatEntry(raw(pid: 2), associatedPackage: "com.two", processName: "com.two")]
        XCTAssertEqual(LogcatFilterPipeline(selectedPackage: "", appOnly: true).filter(entries).count, 2)
        XCTAssertEqual(LogcatFilterPipeline(selectedPackage: nil, appOnly: true).filter(entries).count, 2)
    }

    func testUniqueSharedUIDDoesNotOverrideConflictingProcessName() {
        let index = LogcatDeviceMetadataIndex(
            processes: [LogcatProcessMetadata(pid: 9, processName: "vendor.unrelated", uid: 10100)],
            packages: [LogcatPackageMetadata(packageName: "com.only.candidate", uid: 10100)], observedAt: start)
        let entry = index.ingest(raw(pid: 9), capturedAt: start + 1)
        XCTAssertNil(entry.associatedPackage)
        XCTAssertEqual(entry.processName, "vendor.unrelated")
    }

    func testLogcatUIDRejectsConflictingPIDSnapshot() {
        let index = LogcatDeviceMetadataIndex(
            processes: [LogcatProcessMetadata(pid: 42, processName: "com.old", uid: 10001)],
            packages: [LogcatPackageMetadata(packageName: "com.old", uid: 10001),
                       LogcatPackageMetadata(packageName: "com.new", uid: 10002)], observedAt: start)
        let result = index.attribution(pid: 42, uid: 10002, at: start + 1)
        XCTAssertEqual(result.uid, 10002)
        XCTAssertNil(result.processName)
        XCTAssertEqual(result.associatedPackage, "com.new")
    }

    func testFiftyThousandSyntheticEntriesRemainAvailable() throws {
        let entries = (0..<50_000).map {
            LogcatEntry(raw(pid: $0 % 32 + 1, level: "I", tag: "Load", message: "synthetic \($0)"),
                        associatedPackage: "com.example", processName: "com.example", capturedAt: start)
        }
        let pipeline = LogcatFilterPipeline(selectedPackage: "com.example", appOnly: true,
                                            minimumLevel: "D", query: try LogcatQuery.parse("tag:Load message:synthetic").get())
        let started = Date()
        let result = pipeline.filter(entries)
        print("Filtered 50,000 Logcat entries in \(Date().timeIntervalSince(started)) seconds")
        XCTAssertEqual(result.count, 50_000)
        XCTAssertEqual(result.last?.message, "synthetic 49999")
    }

    func testPIDLimitEvictsWholeOldestHistory() {
        var index = LogcatDeviceMetadataIndex()
        for pid in 1...4_096 {
            for n in 0..<32 {
                index.recordProcess(.init(pid: pid, processName: "com.example.old"),
                                    observedAt: start + Double(n))
            }
        }
        index.recordProcess(.init(pid: 1, processName: "com.example.active"), observedAt: start + 100)
        for pid in 4_097...4_160 {
            index.recordProcess(.init(pid: pid, processName: "com.example.new"), observedAt: start + 101)
            XCTAssertEqual(index.processSnapshots.count, 4_096)
        }
        XCTAssertEqual(index.process(pid: 1, at: start + 100)?.processName, "com.example.active")
        XCTAssertLessThanOrEqual(index.processSnapshots[1]?.count ?? 0, 32)
        XCTAssertEqual(index.process(pid: 4_160, at: start + 101)?.processName, "com.example.new")
    }
}
