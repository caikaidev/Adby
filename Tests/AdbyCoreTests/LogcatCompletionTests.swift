import XCTest
@testable import AdbyCore

final class LogcatCompletionTests: XCTestCase {

    func testTokenParsesFieldPrefixOperatorAndNegation() {
        let tag = LogcatCompletion.token(in: "tag:Net")
        XCTAssertEqual(tag.field, .tag)
        XCTAssertEqual(tag.prefix, "tag:")
        XCTAssertEqual(tag.value, "Net")
        XCTAssertFalse(tag.negated)

        let negatedRegex = LogcatCompletion.token(in: "tag:Foo & -tag~:^Ok")
        XCTAssertEqual(negatedRegex.field, .tag)
        XCTAssertEqual(negatedRegex.prefix, "-tag~:")
        XCTAssertEqual(negatedRegex.op, "~")
        XCTAssertTrue(negatedRegex.negated)
        XCTAssertEqual(negatedRegex.value, "^Ok")

        let missingValue = LogcatCompletion.token(in: "(level:")
        XCTAssertEqual(missingValue.field, .level)
        XCTAssertEqual(missingValue.prefix, "level:")
        XCTAssertEqual(missingValue.value, "")

        let bare = LogcatCompletion.token(in: "lev")
        XCTAssertEqual(bare.field, .freeText)
        XCTAssertEqual(bare.prefix, "")
        XCTAssertEqual(bare.value, "lev")
    }

    func testUnknownColonAndTrailingColonFallBackToFreeText() {
        let unknown = LogcatCompletion.token(in: "10:30")
        XCTAssertEqual(unknown.field, .freeText)
        XCTAssertEqual(unknown.value, "10:30")
        let tagWithColon = LogcatCompletion.token(in: "tag:ActivityManager:create")
        XCTAssertEqual(tagWithColon.field, .freeText, "An unknown key must not suggest unrelated field values")
    }

    func testFieldOnlySuggestsItsOwnValues() {
        let vocabulary = LogcatCompletionVocabulary(tags: ["NetworkClient", "age:1h"],
                                                    packages: ["com.example.app"],
                                                    processes: ["com.example.app"],
                                                    pids: ["4242"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "age:1h"), vocabulary: vocabulary),
                       ["age:1h"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "tag:age:1h"), vocabulary: vocabulary),
                       [], "A tag value must not pull in age presets")
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "tag:net"), vocabulary: vocabulary),
                       ["tag:NetworkClient"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "-tag:net"), vocabulary: vocabulary),
                       ["-tag:NetworkClient"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "pid:"), vocabulary: vocabulary),
                       ["pid:4242"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "level:"), vocabulary: vocabulary),
                       LogcatCompletion.levelValues.map { "level:" + $0 })
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "message:net"), vocabulary: vocabulary),
                       [])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "package:mine"), vocabulary: vocabulary),
                       ["package:mine"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "TAG:net"), vocabulary: vocabulary),
                       ["TAG:NetworkClient"], "Field keys are case-insensitive and the typed prefix is preserved")
    }

    func testOperatorsThatDoNotSupportValuesAreNotSuggested() {
        let vocabulary = LogcatCompletionVocabulary(pids: ["4242"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "pid~:4"), vocabulary: vocabulary), [])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "level=:W"), vocabulary: vocabulary), [])
    }

    func testFreeTextSuggestsFieldNamesAndHistory() {
        let vocabulary = LogcatCompletionVocabulary(history: ["tag:NetworkClient level:W"])
        XCTAssertEqual(Array(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "tag"), vocabulary: vocabulary).prefix(2)),
                       ["tag:", "tag=:"])
        XCTAssertTrue(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "net"), vocabulary: vocabulary)
            .contains("tag:NetworkClient level:W"))
    }

    func testQuotedAndSpacedValuesAreNotSuggested() {
        let vocabulary = LogcatCompletionVocabulary(tags: ["NetworkClient"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "tag:\"Net"), vocabulary: vocabulary),
                       ["tag:NetworkClient"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "tag:Net work"), vocabulary: vocabulary), [])
    }

    func testCandidatesCapAndDedupe() {
        let tags = (0..<80).map { "Tag\($0)" } + ["Tag1"]
        let vocabulary = LogcatCompletionVocabulary(tags: tags)
        let candidates = LogcatCompletion.candidates(for: LogcatCompletion.token(in: "tag:"), vocabulary: vocabulary)
        XCTAssertEqual(candidates.count, LogcatCompletion.maximumCandidates)
        XCTAssertEqual(Set(candidates).count, candidates.count)
    }

    func testAnchoredMatchesRankBeforeContainsMatches() {
        let vocabulary = LogcatCompletionVocabulary(tags: ["MyNetwork", "NetworkClient", "network"])
        XCTAssertEqual(LogcatCompletion.candidates(for: LogcatCompletion.token(in: "tag:network"), vocabulary: vocabulary),
                       ["tag:NetworkClient", "tag:network", "tag:MyNetwork"])
    }

    func testVocabularyRanksByFrequencyThenName() {
        func line(_ tag: String, package: String = "com.example.app") -> LogcatEntry {
            LogcatEntry("2025-01-10 12:00:00.000 42 999 I \(tag): hello",
                        associatedPackage: package, processName: package,
                        capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
        }
        let entries = [line("App"), line("App"), line("App"),
                       line("Other", package: "com.example.other")]
        let vocabulary = LogcatCompletionVocabulary.build(from: entries)
        XCTAssertEqual(vocabulary.tags, ["App", "Other"])
        XCTAssertEqual(vocabulary.packages, ["com.example.app", "com.example.other"])
        XCTAssertEqual(vocabulary.processes, ["com.example.app", "com.example.other"])

        let mixed = LogcatCompletionVocabulary.build(from: [
            LogcatEntry("a", associatedPackage: "b", processName: "b", capturedAt: Date()),
            LogcatEntry("b", associatedPackage: "a", processName: "a", capturedAt: Date()),
            LogcatEntry("c", associatedPackage: "a", processName: "a", capturedAt: Date()),
        ])
        XCTAssertEqual(mixed.packages, ["a", "b"])
        XCTAssertEqual(mixed.pids, [])
    }

    func testVocabularyBuildIsBounded() {
        let entries = (0..<20).map {
            LogcatEntry("line \($0)", associatedPackage: "com.example.pkg\($0)", processName: "p\($0)",
                        capturedAt: Date())
        }
        let vocabulary = LogcatCompletionVocabulary.build(from: entries, limit: 5)
        XCTAssertEqual(vocabulary.packages.count, 5)
        XCTAssertEqual(vocabulary.processes.count, 5)
    }

    func testAppendMissingKeepsWindowOrder() {
        var vocabulary = LogcatCompletionVocabulary(packages: ["com.example.first"],
                                                    processes: ["com.example.first"])
        vocabulary.appendMissing(packages: ["com.example.first", "com.example.second"], processes: [])
        XCTAssertEqual(vocabulary.packages, ["com.example.first", "com.example.second"])
        XCTAssertEqual(vocabulary.processes, ["com.example.first"])
    }
}
