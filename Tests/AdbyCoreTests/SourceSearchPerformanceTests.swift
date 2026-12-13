#if os(macOS)
import XCTest
import CoreServices
@testable import AdbyCore

final class SourceSearchPerformanceTests: XCTestCase {
    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("source-performance-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    @discardableResult
    private func write(_ root: URL, _ name: String, _ text: String) throws -> String {
        let file = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }
    private func git(_ root: URL, _ arguments: [String]) throws {
        let result = CommandRunner.run("/usr/bin/git", ["-C", root.path] + arguments,
                                       environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0, String(decoding: result.1, as: UTF8.self))
    }
    private func expect(_ manifest: SourceFileManifest, roots: [URL], file: StaticString = #filePath, line: UInt = #line) throws {
        let oracle = try ProjectSources.files(roots: roots.map(\.path), cancellation: CommandCancellation())
        // FSEvents is asynchronous. Use a bounded observable condition, not a
        // fixed delay that could mask failed invalidation.
        let deadline = Date().addingTimeInterval(3)
        var actual: [String] = []
        repeat {
            actual = try manifest.files(cancellation: CommandCancellation())
            if actual == oracle { break }
            Thread.sleep(forTimeInterval: 0.02)
        } while Date() < deadline
        XCTAssertEqual(actual, oracle, file: file, line: line)
    }

    func testFastMatchingIsIdenticalToOriginalCharacterBasedSearch() throws {
        let root = try root()
        let texts = [
            "", "\n\n", "aaaaa aaaaa\n\nneedle\nlast needle", "line\r\nneedle\r\nlast",
            "needle\rnext\nneedle", "e\u{301} é K K \u{037e} ; \u{1fef} `",
            "👨‍👩‍👧 👩 🇺🇸 🇺 क्‍ष क \u{200d}\nneedle",
            "first\u{2028}second\n\u{301}needle\nneedle\u{301}",
            String(repeating: "x", count: 500) + "needle\nneedle\n",
            String(repeating: "a", count: ProjectSources.maximumFileBytes),
            String(repeating: "\n", count: 5_000) + "needle"
        ]
        let queries = ["", "a", "aaaaa", "needle", "absent", "e", "é", "e\u{301}", "K", "K",
                       ";", "\u{037e}", "`", "👩", "👨‍👩‍👧", "🇺", "क", "\n", "\r\n", "needle\nlast"]
        for (index, text) in texts.enumerated() {
            let path = try write(root, "\(index).txt", text)
            for query in queries {
                let expected = text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { offset, part in
                    part.contains(query) ? ProjectSources.Hit(path: path, line: offset + 1, preview: String(part.prefix(400))) : nil
                }
                for limit in [0, 1, 300] {
                    let actual = try ProjectSources.search(files: [path], query: query, content: true,
                        internalLookup: true, limit: limit, cancellation: CommandCancellation())
                    XCTAssertEqual(actual.hits, Array(expected.prefix(limit)), "fixture \(index), query \(query.debugDescription)")
                    XCTAssertEqual(actual.truncated, expected.count > limit)
                    XCTAssertEqual(actual.skipped, 0)
                }
            }
        }
    }

    func testProgressIsOrderedBoundedAndCancellationStopsInsideBatch() throws {
        let root = try root()
        let path = try write(root, "a.kt", String(repeating: "needle needle\n", count: 401))
        let binary = try write(root, "binary", "\0needle")
        let invalid = root.appendingPathComponent("invalid")
        try Data([0xff, 0xfe]).write(to: invalid)
        var batches: [ProjectSources.Results] = []
        let result = try ProjectSources.search(files: [binary, invalid.path, path], query: "needle", content: true,
                                               cancellation: CommandCancellation(), onBatch: { batches.append($0) })
        XCTAssertEqual(result.hits.count, 300)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.skipped, 2)
        XCTAssertEqual(batches.first?.hits.count, 1)
        XCTAssertGreaterThan(batches.count, 1)
        XCTAssertLessThanOrEqual(batches.count, 300)
        var count = 0
        for batch in batches {
            XCTAssertGreaterThan(batch.hits.count, count)
            XCTAssertEqual(batch.hits, Array(result.hits.prefix(batch.hits.count)))
            XCTAssertEqual(batch.skipped, 2)
            count = batch.hits.count
        }
        let token = CommandCancellation()
        var calls = 0
        XCTAssertThrowsError(try ProjectSources.search(files: [path], query: "needle", content: true, cancellation: token) { _ in
            calls += 1; token.cancel()
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(calls, 1)
        let fifo = root.appendingPathComponent("pipe").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        let started = Date()
        XCTAssertThrowsError(try ProjectSources.load(fifo, cancellation: CommandCancellation()))
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
    }

    func testManifestCachesAndIncrementallyHandlesSpecialPathsAndExtraRoots() throws {
        let root = try root(), extra = try self.root()
        let first = try write(root, "module/First.kt", "first")
        try write(extra, "Other.java", "other")
        let manifest = SourceFileManifest(roots: [root.path, extra.path, root.path])
        try expect(manifest, roots: [root, extra])
        // Drain initial file-creation events before checking cache reuse.
        Thread.sleep(forTimeInterval: 0.1)
        try expect(manifest, roots: [root, extra])
        let scans = manifest.fullScans + manifest.subtreeScans
        for _ in 0..<3 { _ = try manifest.files(cancellation: CommandCancellation()) }
        XCTAssertEqual(manifest.fullScans + manifest.subtreeScans, scans)
        let full = manifest.fullScans
        try write(root, "module/[:] 中文\nname.kt", "needle")
        try expect(manifest, roots: [root, extra])
        XCTAssertEqual(manifest.fullScans, full, "Ordinary additions refresh only the affected subtree")
        XCTAssertGreaterThan(manifest.subtreeScans, 0)
        try write(root, "[:glob]* 中文\n/special.kt", "needle")
        try expect(manifest, roots: [root, extra])
        try FileManager.default.moveItem(atPath: first, toPath: root.appendingPathComponent("Renamed.kt").path)
        try expect(manifest, roots: [root, extra])
        try FileManager.default.removeItem(at: root.appendingPathComponent("module"))
        try expect(manifest, roots: [root, extra])
        try write(extra, "Added.kt", "added")
        try expect(manifest, roots: [root, extra])
        let before = manifest.fullScans
        _ = try manifest.files(cancellation: CommandCancellation(), forceRefresh: true)
        XCTAssertEqual(manifest.fullScans, before + 1)
    }

    func testIgnorePolicyAndExternalConfigInvalidateCachedManifest() throws {
        let root = try root(), outside = try self.root()
        try git(root, ["init", "--quiet"])
        try write(root, "module/Keep.kt", "needle")
        try write(root, "module/Hidden.kt", "needle")
        try git(root, ["add", "."])
        let manifest = SourceFileManifest(roots: [root.path])
        try expect(manifest, roots: [root])
        try write(root, "module/.gitignore", "*.kt\n!Keep.kt\n")
        try expect(manifest, roots: [root])
        try write(root, "module/.gitignore", "*.kt\n!Hidden.kt\n")
        try expect(manifest, roots: [root])
        try FileManager.default.removeItem(at: root.appendingPathComponent("module/.gitignore"))
        try expect(manifest, roots: [root])
        let excludes = try write(outside, "global excludes", "Keep.kt\n")
        let config = try write(outside, "included 中文\nconfig", "[core]\nexcludesFile = \"\(excludes)\"\n")
        try git(root, ["config", "include.path", config])
        try expect(manifest, roots: [root])
        // No watched source path changes: external ignore/config stamps must work.
        try write(outside, "global excludes", "Hidden.kt\n")
        XCTAssertEqual(try manifest.files(cancellation: CommandCancellation()),
                       try ProjectSources.files(roots: [root.path], cancellation: CommandCancellation()))
        try write(outside, "included 中文\nconfig", "[core]\nexcludesFile = /dev/null\n")
        try expect(manifest, roots: [root])
        let token = CommandCancellation(); token.cancel()
        XCTAssertThrowsError(try manifest.files(cancellation: token, forceRefresh: true))
        try expect(manifest, roots: [root])
    }

    func testNestedRepositorySubtreeAndSeparateGitMetadata() throws {
        let root = try root(), external = try self.root()
        try git(root, ["init", "--quiet", "--separate-git-dir", external.appendingPathComponent("metadata").path])
        let nested = root.appendingPathComponent("module/library")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try git(nested, ["init", "--quiet"])
        try write(nested, "Library.kt", "library")
        let manifest = SourceFileManifest(roots: [root.path])
        try expect(manifest, roots: [root])
        try write(nested, "Added.kt", "added")
        try expect(manifest, roots: [root])
        try write(nested, ".gitignore", "Added.kt\n")
        try expect(manifest, roots: [root])
        let outer = try write(root, "module/Outer.kt", "outer")
        try expect(manifest, roots: [root])
        try write(external, "metadata/info/exclude", "Outer.kt\n")
        try expect(manifest, roots: [root])
        XCTAssertFalse(try manifest.files(cancellation: CommandCancellation()).contains(outer))
        let subtree = SourceFileManifest(roots: [root.appendingPathComponent("module").path])
        try expect(subtree, roots: [root.appendingPathComponent("module")])
        try write(root, ".gitignore", "Outer.kt\nlibrary/\n")
        try expect(subtree, roots: [root.appendingPathComponent("module")])
    }

    func testSourceContentsAreAlwaysReadAgain() throws {
        let root = try root(), path = try write(root, "Page.kt", "first")
        let manifest = SourceFileManifest(roots: [root.path])
        let files = try manifest.files(cancellation: CommandCancellation())
        XCTAssertEqual(try ProjectSources.search(files: files, query: "first", content: true, cancellation: CommandCancellation()).hits.count, 1)
        try write(root, "Page.kt", "other")
        XCTAssertTrue(try ProjectSources.search(files: files, query: "first", content: true, cancellation: CommandCancellation()).hits.isEmpty)
        XCTAssertEqual(try ProjectSources.search(files: files, query: "other", content: true, cancellation: CommandCancellation()).hits.count, 1)
        try FileManager.default.removeItem(atPath: path)
        let result = try ProjectSources.search(files: files, query: "other", content: true, cancellation: CommandCancellation())
        XCTAssertTrue(result.hits.isEmpty)
        XCTAssertEqual(result.skipped, 1)
    }

    func testCancelledRefreshIsNotPublishedAndNextRequestRecovers() throws {
        let root = try root()
        try write(root, "First.kt", "needle")
        let manifest = SourceFileManifest(roots: [root.path])
        _ = try manifest.files(cancellation: CommandCancellation())
        let token = CommandCancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { token.cancel() }
        let started = Date()
        XCTAssertThrowsError(try manifest.files(cancellation: token, forceRefresh: true)) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        try write(root, "Second.kt", "needle")
        try write(root, ".gitignore", "First.kt\n")
        try expect(manifest, roots: [root])
    }

    func testLostEventsAndRootChangesRequireFullScan() {
        for flag in [kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped,
                     kFSEventStreamEventFlagKernelDropped, kFSEventStreamEventFlagRootChanged,
                     kFSEventStreamEventFlagEventIdsWrapped, kFSEventStreamEventFlagMount,
                     kFSEventStreamEventFlagUnmount] {
            XCTAssertTrue(SourceFileManifest.requiresFullScan(UInt32(flag)))
        }
        XCTAssertFalse(SourceFileManifest.requiresFullScan(UInt32(kFSEventStreamEventFlagHistoryDone)))
        XCTAssertFalse(SourceFileManifest.requiresFullScan(UInt32(kFSEventStreamEventFlagItemCreated)))
        XCTAssertTrue(SourceFileManifest.canWatch(systemConfigStatus: 0, environment: [:]))
        XCTAssertFalse(SourceFileManifest.canWatch(systemConfigStatus: 1, environment: [:]))
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_CONFIG"] {
            XCTAssertFalse(SourceFileManifest.canWatch(systemConfigStatus: 0, environment: [key: "/alternate"]))
        }
    }

    func testRetargetedRootAndPreservedIgnoreTimestampsInvalidate() throws {
        let first = try root(), second = try self.root(), outside = try self.root()
        try write(first, "First.kt", "needle")
        try write(second, "One.kt", "needle")
        try write(second, "Two.kt", "needle")
        let link = outside.appendingPathComponent("linked-root")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        let manifest = SourceFileManifest(roots: [link.path])
        try expect(manifest, roots: [link])
        Thread.sleep(forTimeInterval: 0.1)
        _ = try manifest.files(cancellation: CommandCancellation())
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
        XCTAssertEqual(try manifest.files(cancellation: CommandCancellation()),
                       try ProjectSources.files(roots: [link.path], cancellation: CommandCancellation()))

        try git(second, ["init", "--quiet"])
        let excludes = try write(outside, "external-ignore", "One.kt\n")
        try git(second, ["config", "core.excludesFile", excludes])
        try expect(manifest, roots: [link])
        var old = stat()
        XCTAssertEqual(stat(excludes, &old), 0)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: excludes))
        try handle.write(contentsOf: Data("Two.kt\n".utf8))
        try handle.close()
        var times = [old.st_atimespec, old.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, excludes, &times, 0), 0)
        var new = stat()
        XCTAssertEqual(stat(excludes, &new), 0)
        XCTAssertEqual(new.st_ino, old.st_ino)
        XCTAssertEqual(new.st_mtimespec.tv_sec, old.st_mtimespec.tv_sec)
        XCTAssertEqual(new.st_mtimespec.tv_nsec, old.st_mtimespec.tv_nsec)
        XCTAssertEqual(try manifest.files(cancellation: CommandCancellation()),
                       try ProjectSources.files(roots: [link.path], cancellation: CommandCancellation()))
    }

    func testGlobalIgnoreConfigurationUsesActualGitEnvironment() throws {
        if ProcessInfo.processInfo.environment["ADBY_SOURCE_GLOBAL_FIXTURE"] != "1" {
            let outside = try root()
            let config = try write(outside, "gitconfig", "")
            var environment = ProcessInfo.processInfo.environment
            environment["ADBY_SOURCE_GLOBAL_FIXTURE"] = "1"
            environment["GIT_CONFIG_GLOBAL"] = config
            environment["GIT_CONFIG_NOSYSTEM"] = "1"
            // Isolate Git environment changes in another test process, never
            // change the user's Git settings or the parent process environment.
            let result = CommandRunner.run("/usr/bin/xcrun",
                ["xctest", "-XCTest", "AdbyCoreTests.SourceSearchPerformanceTests/testGlobalIgnoreConfigurationUsesActualGitEnvironment",
                 Bundle(for: Self.self).bundlePath], environment: environment, timeout: 30)
            XCTAssertEqual(result.0, 0, String(decoding: result.1, as: UTF8.self))
            XCTAssertTrue(String(decoding: result.1, as: UTF8.self).contains("Executed 1 test"))
            return
        }
        let config = try XCTUnwrap(ProcessInfo.processInfo.environment["GIT_CONFIG_GLOBAL"])
        let root = try root(), noGit = try self.root(), outside = try self.root()
        try git(root, ["init", "--quiet"])
        for folder in [root, noGit] {
            try write(folder, "Ignored.kt", "needle")
            try write(folder, "Allowed.kt", "needle")
        }
        let manifest = SourceFileManifest(roots: [root.path, noGit.path])
        try expect(manifest, roots: [root, noGit])
        let excludes = try write(outside, "global ignore", "Ignored.kt\n")
        try git(root, ["config", "--file", config, "core.excludesFile", excludes])
        try expect(manifest, roots: [root, noGit])
        XCTAssertFalse(try manifest.files(cancellation: CommandCancellation()).contains { $0.hasSuffix("/Ignored.kt") })
        try write(outside, "global ignore", "Allowed.kt\n")
        XCTAssertEqual(try manifest.files(cancellation: CommandCancellation()),
                       try ProjectSources.files(roots: [root.path, noGit.path], cancellation: CommandCancellation()))
    }
}
#endif
