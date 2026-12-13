#if os(macOS)
import XCTest
@testable import AdbyCore

final class ProjectSourcesTests: XCTestCase {
    private var previousLanguage = AppLanguage.english
    override func setUp() {
        super.setUp()
        previousLanguage = Localization.shared.language
        Localization.shared.use(.english)
    }
    override func tearDown() {
        Localization.shared.use(previousLanguage)
        super.tearDown()
    }
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("source tests \(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    @discardableResult
    private func write(_ root: URL, _ name: String, _ text: String) throws -> String {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
    private func git(_ root: URL, _ args: [String]) throws {
        let result = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                       environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0, String(decoding: result.1, as: UTF8.self))
    }
    private func files(_ root: URL) throws -> [String] {
        try ProjectSources.files(roots: [root.path], cancellation: CommandCancellation())
    }

    func testGitUntrackedIgnoredTrackedIgnoredAndSpecialPaths() throws {
        let root = try root()
        try git(root, ["init", "--quiet"])
        let tracked = try write(root, "app/src/main/Main.kt", "class Main")
        try git(root, ["add", "."])
        let special = try write(root, "app/src/debug/-中文: test\nname.kt", "first\nneedle [literal]\n")
        let excluded = try write(root, "app/src/release/ignored.kt", "needle")
        try write(root, ".gitignore", "ignored.kt\nMain.kt\n")
        let listed = try files(root)
        XCTAssertTrue(listed.contains(special))
        XCTAssertFalse(listed.contains(excluded))
        XCTAssertFalse(listed.contains(tracked))
        let result = try ProjectSources.search(files: listed, query: "[literal]", content: true, cancellation: CommandCancellation())
        XCTAssertEqual(result.hits.map(\.path), [special])
        XCTAssertEqual(result.hits.first?.line, 2)
        let subtree = try ProjectSources.files(roots: [root.appendingPathComponent("app").path], cancellation: CommandCancellation())
        XCTAssertEqual(subtree, [special])
    }

    func testNonGitNestedIgnoresNegationChangesRenameDeleteAndExtraRoots() throws {
        let root = try root(), extra = try self.root()
        let keep = try write(root, "src/keep.kt", "keep")
        let ignored = try write(root, "src/ignored.kt", "ignore")
        try write(root, "src/.gitignore", "*.kt\n!keep.kt\n")
        let extraPath = try write(extra, "Other.java", "class Other")
        var listed = try ProjectSources.files(roots: [root.path, extra.path, root.path], cancellation: CommandCancellation())
        XCTAssertEqual(listed.filter { $0 == keep }.count, 1)
        XCTAssertTrue(listed.contains(extraPath))
        XCTAssertFalse(listed.contains(ignored))
        try write(root, "src/.gitignore", "")
        XCTAssertTrue(try files(root).contains(ignored))
        let renamed = root.appendingPathComponent("src/Renamed.kt")
        try FileManager.default.moveItem(atPath: keep, toPath: renamed.path)
        try FileManager.default.removeItem(atPath: ignored)
        listed = try files(root)
        XCTAssertTrue(listed.contains(renamed.path))
        XCTAssertFalse(listed.contains(keep))
        XCTAssertFalse(listed.contains(ignored))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path))
    }

    func testFourFiveCharacterGateLiteralInternalAndFilenameSearch() throws {
        let root = try root()
        let file = try write(root, "a.kt", "abcd\nabcde\n.*[x]\n短\n")
        let token = CommandCancellation()
        XCTAssertTrue(try ProjectSources.search(files: [file], query: "abcd", content: true, cancellation: token).hits.isEmpty)
        XCTAssertEqual(try ProjectSources.search(files: [file], query: "abcde", content: true, cancellation: token).hits.first?.line, 2)
        XCTAssertEqual(try ProjectSources.search(files: [file], query: ".*[x]", content: true, cancellation: token).hits.first?.line, 3)
        XCTAssertEqual(try ProjectSources.search(files: [file], query: "短", content: true, internalLookup: true, cancellation: token).hits.first?.line, 4)
        XCTAssertEqual(try ProjectSources.search(files: [file], query: "a", content: false, cancellation: token).hits.count, 1)
        XCTAssertEqual(try ProjectSources.search(files: [file], query: "", content: false, cancellation: token).hits.count, 1)
        let result = try ProjectSources.search(files: [file], query: "a", content: true, internalLookup: true, limit: 1, cancellation: token)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.hits.count, 1)
        let term = PageInspection.SearchTerm(kind: .text, label: "[", patterns: ["["], globs: ["*.kt"], fixedString: true)
        XCTAssertEqual(try ProjectSources.matches(files: [file], term: term, cancellation: token).hits.first?.line, 3)
    }

    func testUnifiedSearchMergesNamesAndContentWithoutDuplicateFileEntries() throws {
        let root = try root()
        let nameOnly = try write(root, "needle-name.kt", "unrelated")
        let both = try write(root, "needle-both.kt", "header\nneedle needle\nneedle")
        let contentOnly = try write(root, "Other.kt", "needle")
        let firstLine = try write(root, "needle-first.kt", "needle")
        let binary = try write(root, "needle-binary", "a\u{0}b")
        let paths = [nameOnly, both, contentOnly, firstLine, binary]
        var batches: [ProjectSources.Results] = []
        let result = try ProjectSources.search(files: paths + paths, query: "needle",
                                               cancellation: CommandCancellation()) { batches.append($0) }
        let expected: [ProjectSources.Hit] = [
            .init(path: both), .init(path: nameOnly),
            .init(path: firstLine), .init(path: binary),
            .init(path: contentOnly, preview: "needle")
        ]
        XCTAssertEqual(result.hits, expected)
        XCTAssertEqual(result.skipped, 0, "Name-matched files are not read for content")
        XCTAssertFalse(result.truncated)
        XCTAssertEqual(batches.last?.hits, expected)
        for batch in batches {
            XCTAssertEqual(Set(batch.hits.map(\.id)).count, batch.hits.count)
            XCTAssertFalse(batch.hits.contains { $0.path == both && $0.line == 1 } &&
                           batch.hits.contains { $0.path == both && $0.line == 2 })
        }
    }

    func testUnifiedShortAndEmptyQueriesStillSearchNames() throws {
        let root = try root()
        let name = try write(root, "Abcd.kt", "no match")
        let content = try write(root, "Other.kt", "abcd")
        let token = CommandCancellation()
        XCTAssertEqual(try ProjectSources.search(files: [name, content], query: "abcd",
                                                 cancellation: token).hits.map(\.path), [name])
        XCTAssertEqual(try ProjectSources.search(files: [name, name, content], query: "",
                                                 cancellation: token).hits.count, 2)
    }

    func testNameSearchIgnoresExtensionAndRanksClosestStem() throws {
        let root = try root()
        let exact = try write(root, "Main.kt", "unrelated")
        let longer = try write(root, "MainViewModel.kt", "unrelated")
        let other = try write(root, "Other.java", "unrelated")
        let token = CommandCancellation()
        XCTAssertTrue(try ProjectSources.search(files: [exact, longer, other], query: "kt",
                                                cancellation: token).hits.isEmpty,
                      "The extension must not participate in name matching")
        XCTAssertEqual(try ProjectSources.search(files: [longer, other, exact], query: "main",
                                                 cancellation: token).hits.map(\.path), [exact, longer])
        XCTAssertEqual(try ProjectSources.search(files: [exact, longer], query: "viewmodel",
                                                 cancellation: token).hits.map(\.path), [longer])
        XCTAssertEqual(try ProjectSources.search(files: [exact], query: "main",
                                                 cancellation: token).hits.first?.path, exact)
    }

    func testUnifiedSearchCapAndCancellationDuringBatch() throws {
        let root = try root()
        let a = try write(root, "needle-a.kt", "needle\nneedle")
        let b = try write(root, "needle-b.kt", "needle")
        // Both files match by name, so each contributes one row and the
        // content hits inside them are omitted.
        for limit in [0, 1, 2, 300] {
            let result = try ProjectSources.search(files: [a, b], query: "needle", limit: limit,
                                                   cancellation: CommandCancellation())
            XCTAssertEqual(result.hits.count, min(limit, 2))
            XCTAssertEqual(result.truncated, limit < 2)
            XCTAssertEqual(Set(result.hits.map(\.id)).count, result.hits.count)
        }
        let token = CommandCancellation()
        var batches = 0
        XCTAssertThrowsError(try ProjectSources.search(files: [a, b], query: "needle",
                                                       cancellation: token) { _ in
            batches += 1
            token.cancel()
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(batches, 1)
    }

    func testSizeBoundaryBinarySymlinkAndCancellation() throws {
        let root = try root()
        let exact = try write(root, "exact.txt", String(repeating: "a", count: ProjectSources.maximumFileBytes))
        XCTAssertEqual(try ProjectSources.load(exact, cancellation: CommandCancellation()).utf8.count, ProjectSources.maximumFileBytes)
        let large = try write(root, "large.txt", String(repeating: "a", count: ProjectSources.maximumFileBytes + 1))
        XCTAssertThrowsError(try ProjectSources.load(large, cancellation: CommandCancellation()))
        let binary = try write(root, "binary", "prefix\u{0}rest")
        XCTAssertThrowsError(try ProjectSources.load(binary, cancellation: CommandCancellation()))
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: exact)
        XCTAssertFalse(try files(root).contains(link.path))
        XCTAssertThrowsError(try ProjectSources.load(link.path, cancellation: CommandCancellation()))
        let token = CommandCancellation(); token.cancel()
        XCTAssertThrowsError(try ProjectSources.files(roots: [root.path], cancellation: token))
        XCTAssertThrowsError(try ProjectSources.load(exact, cancellation: token))
        XCTAssertThrowsError(try ProjectSources.search(files: [exact], query: "", content: false, cancellation: token))
    }

    func testXMLMultiModuleVariantIncludeAndCodeEvidence() throws {
        let root = try root()
        let paths = try ["app/src/main/res/layout/item.xml", "other/src/main/res/layout/item.xml",
                         "app/src/debug/res/layout-land/item.xml"].map {
            try write(root, $0, "<TextView android:id=\"@+id/title\"/>")
        }
        let parent = try write(root, "app/src/main/res/layout/page.xml", "<include\n layout=\"@layout/item\" />")
        let code = try write(root, "app/src/main/Page.kt", "setContentView(R.layout.page)")
        let unrelated = try write(root, "app/src/main/res/layout/other.xml", "<View tools:context=\"Page\"/>")
        let index = try SourceCandidateIndex().snapshot(files: try files(root), cancellation: CommandCancellation())
        let result = try SourceCandidates.locate(.init(id: "title", layout: "res/layout/item.xml"),
                                                index: index, cancellation: CommandCancellation())
        let found = Set(result.candidates.map { $0.hit.path })
        for path in paths + [parent, code] { XCTAssertTrue(found.contains(path), path) }
        XCTAssertFalse(found.contains(unrelated))
        XCTAssertTrue(result.note.contains("ambiguous"))
        XCTAssertTrue(result.candidates.contains { $0.hit.path == parent && $0.evidence.contains("XML include of a candidate layout") })
    }

    func testComposeTextResourceTagAndInsufficientClues() throws {
        let root = try root()
        try write(root, "res/values/strings.xml", "<string name=\"welcome\">Welcome back</string>")
        let code = try write(root, "Page.kt", """
            class Page {
              setContent { Welcome() }
            }
            @Composable
            fun Welcome() {
              Text(stringResource(R.string.welcome))
              Modifier.testTag("greeting")
            }
            """)
        let index = try SourceCandidateIndex().snapshot(files: try files(root), cancellation: CommandCancellation())
        let result = try SourceCandidates.locate(.init(text: "Welcome back", tag: "greeting", owners: ["Page"]),
                                                index: index, cancellation: CommandCancellation())
        let hits = result.candidates.filter { $0.hit.path == code }
        XCTAssertTrue(hits.contains { $0.hit.line == 2 && $0.evidence.contains { $0.contains("setContent") } })
        XCTAssertTrue(hits.contains { $0.hit.line == 6 && $0.evidence.contains("Resource reference for visible text") })
        XCTAssertTrue(hits.contains { $0.hit.line == 7 && $0.evidence.contains { $0.contains("tag literal") } })
        XCTAssertTrue(hits.contains { $0.hit.line == 5 })
        let unknown = try SourceCandidates.locate(.init(), index: index, cancellation: CommandCancellation())
        XCTAssertTrue(unknown.candidates.isEmpty)
        XCTAssertTrue(unknown.note.contains("exact source cannot be confirmed"))
        XCTAssertTrue(unknown.note.contains("No tag"))
    }

    func testSharedIndexInvalidatesSameSizeEditsAndIgnoredFiles() throws {
        let root = try root(), index = SourceCandidateIndex()
        let path = try write(root, "Page.kt", "val a = 1")
        _ = try index.snapshot(files: try files(root), cancellation: CommandCancellation())
        try write(root, "Page.kt", "val b = 2")
        let updated = try index.snapshot(files: try files(root), cancellation: CommandCancellation())
        XCTAssertEqual(updated.lines.first?.preview, "val b = 2")
        try write(root, ".gitignore", "Page.kt\n")
        XCTAssertFalse(try index.snapshot(files: try files(root), cancellation: CommandCancellation()).lines.contains { $0.path == path })
    }

    func testEditorArgumentsAreNotShellParsedAndPreservePathPlaceholders() {
        let path = "/a b/$(touch nope)/{line}:你好.kt"
        XCTAssertEqual(SourceEditor(executable: "/bin/code", arguments: ["--goto", "{path}:{line}"])
            .expandedArguments(path: path, line: 12), ["--goto", path + ":12"])
        XCTAssertEqual(SourceEditor(executable: "/bin/studio", arguments: ["--line", "{line}", "{path}"])
            .expandedArguments(path: path, line: 0), ["--line", "1", path])
    }

    func testCaptureParsersRejectCancelledWork() throws {
        XCTAssertThrowsError(try PageInspection.parseUIAutomatorDump("<hierarchy/>", isCancelled: { true }))
        XCTAssertThrowsError(try PageInspection.parseAndroidCLILayout(Data("[]".utf8), isCancelled: { true }))
        var id = 0
        XCTAssertThrowsError(try PageInspection.parseViewDump(Data(), package: "app", nextID: &id, isCancelled: { true }))
        let snapshot = try PageInspection.parseAndroidCLILayout(Data(#"[{"content":[{"resource-id":"greeting","testTag":"title"}]}]"#.utf8))
        let node = try XCTUnwrap(snapshot.nodes(applicationOnly: false).first)
        XCTAssertFalse(node.hasViewProperties, "Accessibility tags are not JDWP View properties")
        XCTAssertEqual(node.sourceTag, "title")
        let xml = try PageInspection.parseUIAutomatorDump(#"<hierarchy><node resource-id="greeting" /></hierarchy>"#)
        XCTAssertEqual(xml.nodes(applicationOnly: false).first?.sourceTag, "greeting")
    }

    func testNestedRepositoryAndConfigCompatibility() throws {
        let root = try root()
        try git(root, ["init", "--quiet"])
        let nested = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try git(nested, ["init", "--quiet"])
        let path = try write(nested, "src/main/Library.kt", "class Library")
        XCTAssertTrue(try files(root).contains(path))
        let old = try JSONDecoder().decode(ProjectConfig.self, from: Data(#"{"package":"app","actions":[]}"#.utf8))
        XCTAssertNil(old.sourceEditor)
        let configured = try JSONDecoder().decode(ProjectConfig.self, from: Data(#"{"package":"app","actions":[],"sourceEditor":{"executable":"/bin/code","arguments":["--goto","{path}:{line}"]}}"#.utf8))
        XCTAssertEqual(configured.sourceEditor?.arguments, ["--goto", "{path}:{line}"])
    }

    func testJDWPSocketReadIsActuallyCancelled() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { Darwin.close(listener) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        }
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let client = accept(listener, nil, nil)
            _ = release.wait(timeout: .now() + 3)
            if client >= 0 { Darwin.close(client) }
            finished.signal()
        }
        defer { release.signal(); _ = finished.wait(timeout: .now() + 3) }
        let cancellation = CommandCancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { cancellation.cancel() }
        let start = Date()
        XCTAssertThrowsError(try JDWPViewDump.dump(port: UInt16(bigEndian: address.sin_port), timeout: 15,
                                                   isCancelled: { cancellation.isCancelled }))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}
#endif
