#if os(macOS)
import AppKit
import Combine
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class SourceBrowserTests: XCTestCase {
    private func root(base: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let root = base.appendingPathComponent("adby-source-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Source operation did not complete")
    }

    func testShowingSearchAcceptsTypingWithoutClickingTheField() async throws {
        _ = NSApplication.shared
        let root = try root(), file = root.appendingPathComponent("Example.kt")
        try "val example = 1".write(to: file, atomically: true, encoding: .utf8)
        let browser = SourceBrowser()
        browser.configure(roots: [root.path])
        // Simulate invoking search from another key window, as ⌘O and the
        // toolbar do in the app.
        let previous = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                                styleMask: [.titled], backing: .buffered, defer: false)
        // ARC owns this window; letting close() release it too over-releases it
        // and crashes later when the autorelease pool drains.
        previous.isReleasedWhenClosed = false
        previous.makeKeyAndOrderFront(nil)
        browser.show()
        previous.close()
        let window = try XCTUnwrap(browser.window)
        defer { window.close() }

        func type(_ character: String, keyCode: UInt16) async throws {
            // Let the real hosting view mount and route a key to the current responder.
            try await Task.sleep(for: .milliseconds(100))
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView, "Search must focus its text field")
            XCTAssertTrue(editor.isFieldEditor)
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode))
            window.sendEvent(event)
        }
        try await type("e", keyCode: 14)
        XCTAssertEqual(browser.query, "e")

        browser.open(path: file.path)
        let preview = try XCTUnwrap(browser.preview)
        XCTAssertTrue(window.makeFirstResponder(preview))
        browser.open(path: file.path)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(window.firstResponder === preview, "Opening a source preview must not grab the search field")

        browser.show()
        try await type("x", keyCode: 7)
        XCTAssertEqual(browser.query, "ex", "Invoking search from the preview should refocus the query")

        XCTAssertTrue(window.makeFirstResponder(preview))
        window.close()
        browser.show()
        XCTAssertTrue(browser.window === window)
        try await type("a", keyCode: 0)
        XCTAssertEqual(browser.query, "exa", "Reopening should focus the existing query")
    }

    func testRenderFileNameAndContentResultsInNarrowSearchList() async throws {
        _ = NSApplication.shared
        let root = try root(base: URL(fileURLWithPath: "/tmp"))
        let directory = root.appendingPathComponent("app/src/main/java/com/example/feature/syntheticfiles")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = directory.appendingPathComponent("ExampleMainActivity.kt")
        let content = directory.appendingPathComponent("OtherScreen.kt")
        try "val title = \"Demo\"".write(to: name, atomically: true, encoding: .utf8)
        try "// Synthetic content result\nval title = \"Example screen\"".write(to: content, atomically: true, encoding: .utf8)
        let browser = SourceBrowser()
        browser.configure(roots: [root.path])
        browser.query = "Example"
        browser.show(inBackground: true)
        let window = try XCTUnwrap(browser.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 744, height: 360))
        try await waitUntil { !browser.isSearching && browser.results.hits.count == 2 }
        XCTAssertEqual(browser.results.hits.first { $0.path == name.path }?.preview, "")
        XCTAssertEqual(browser.results.hits.first { $0.path == content.path }?.preview, "val title = \"Example screen\"")
        if let path = ProcessInfo.processInfo.environment["ADBY_SOURCE_FILENAME_SCREENSHOT"] {
            let host = try XCTUnwrap(window.contentView)
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try reviewFixturePNG(bitmap).write(to: URL(fileURLWithPath: path))
        }
    }

    func testRealWindowCloseReopenContinuousSearchAndProjectIsolation() async throws {
        _ = NSApplication.shared
        let root = try root(), other = try self.root()
        let first = root.appendingPathComponent("First.kt"), last = other.appendingPathComponent("Last.java")
        try "val old = 1".write(to: first, atomically: true, encoding: .utf8)
        try "class Last {}".write(to: last, atomically: true, encoding: .utf8)
        let browser = SourceBrowser()
        browser.configure(roots: [root.path])
        browser.show(inBackground: true)
        defer { browser.window?.close() }
        let originalWindow = try XCTUnwrap(browser.window)
        for index in 0..<100 { browser.query = "\(index)" }
        browser.open(path: first.path, inBackground: true)
        originalWindow.close()
        XCTAssertFalse(browser.isOpen)
        XCTAssertTrue(browser.text.isEmpty)
        browser.show(inBackground: true)
        XCTAssertTrue(browser.window === originalWindow)
        browser.configure(roots: [other.path])
        browser.query = "Last"
        browser.open(path: last.path, inBackground: true)
        try await waitUntil { browser.text == "class Last {}" && browser.results.hits.count == 1 }
        XCTAssertEqual(browser.results.hits.first?.path, last.path)
        XCTAssertEqual(browser.path, last.path)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(browser.text, "class Last {}")
        originalWindow.close()
        browser.query = "First"
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(browser.text.isEmpty)
        XCTAssertFalse(browser.isOpen)
    }

    func testProgressiveResultsThenNewQueryProjectChangeAndClose() async throws {
        _ = NSApplication.shared
        let root = try root(base: URL(fileURLWithPath: "/tmp")), other = try self.root()
        let first = root.appendingPathComponent("000-Example.kt")
        let source = (0..<50).map { "val needle\($0) = \"needle\"" }.joined(separator: "\n")
        try source.write(to: first, atomically: true, encoding: .utf8)
        // Real Unicode work leaves time to exercise intermediate states even
        // with release optimizations; no artificial worker delay or fake batches.
        let filler = Data(String(repeating: "unrelated e\u{301} text\n", count: 32_768).utf8)
        for index in 0..<24 { try filler.write(to: root.appendingPathComponent("filler-\(index).txt")) }
        let last = other.appendingPathComponent("Last.kt")
        try "other value".write(to: last, atomically: true, encoding: .utf8)
        let browser = SourceBrowser()
        browser.configure(roots: [root.path])
        browser.query = "needle"
        var partials: [Int] = []
        let observation = browser.$results.sink { result in
            if browser.isSearching && !result.hits.isEmpty { partials.append(result.hits.count) }
        }
        defer { observation.cancel(); browser.window?.close() }
        browser.show(inBackground: true)
        browser.open(path: first.path, inBackground: true)
        try await waitUntil { !browser.isSearching && browser.results.hits.count == 50 }
        XCTAssertFalse(partials.isEmpty, "Real worker batches must reach the native window before completion")
        XCTAssertEqual(partials, partials.sorted())
        XCTAssertTrue(partials.allSatisfy { $0 <= 50 })
        let completed = browser.status
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(browser.status, completed, "A late batch cannot restore the searching footer")

        browser.search()
        try await waitUntil { browser.isSearching && !browser.results.hits.isEmpty }
        if let path = ProcessInfo.processInfo.environment["ADBY_SOURCE_PROGRESS_SCREENSHOT"] {
            let host = try XCTUnwrap(browser.window?.contentView)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try reviewFixturePNG(bitmap).write(to: URL(fileURLWithPath: path))
        }
        browser.query = "abcd"
        XCTAssertTrue(browser.isSearching)
        XCTAssertTrue(browser.areResultsStale)
        XCTAssertEqual(browser.results.hits.count, 50, "Previous rows stay while the new query runs")
        try await waitUntil { !browser.isSearching }
        XCTAssertTrue(browser.results.hits.isEmpty)
        XCTAssertFalse(browser.areResultsStale)
        browser.query = "needle"
        try await waitUntil { browser.isSearching && !browser.results.hits.isEmpty }
        browser.configure(roots: [other.path])
        browser.query = "other"
        try await waitUntil { !browser.isSearching && browser.results.hits.count == 1 }
        XCTAssertEqual(browser.results.hits.first?.path, last.path)

        browser.configure(roots: [root.path])
        browser.query = "needle"
        try await waitUntil { browser.isSearching && !browser.results.hits.isEmpty }
        browser.window?.close()
        XCTAssertFalse(browser.isSearching)
        let closed = browser.results.hits
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(browser.results.hits, closed)
        browser.show(inBackground: true)
        browser.query = "unrelated"
        try await waitUntil { !browser.isSearching && browser.results.truncated }
        XCTAssertTrue(browser.results.hits.allSatisfy { $0.path != first.path })
    }

    func testUnifiedSearchDeduplicatesNameAndContentInSameFile() async throws {
        _ = NSApplication.shared
        let root = try root()
        let both = root.appendingPathComponent("needle.kt")
        let name = root.appendingPathComponent("needle-name.kt")
        let content = root.appendingPathComponent("Other.kt")
        try "header\nneedle".write(to: both, atomically: true, encoding: .utf8)
        try "unrelated".write(to: name, atomically: true, encoding: .utf8)
        try "needle".write(to: content, atomically: true, encoding: .utf8)
        let browser = SourceBrowser()
        browser.configure(roots: [root.path])
        browser.query = "needle"
        browser.show(inBackground: true)
        defer { browser.window?.close() }
        try await waitUntil { !browser.isSearching && browser.results.hits.count == 3 }
        // A name match keeps one filename row even though the file also matches
        // by content; the content hits inside it are not repeated.
        XCTAssertEqual(browser.results.hits.filter { $0.path == both.path }, [.init(path: both.path)])
        XCTAssertTrue(browser.results.hits.contains { $0.path == content.path && $0.preview == "needle" })
        XCTAssertTrue(browser.results.hits.contains { $0.path == name.path })
        browser.query = "need"
        try await waitUntil { !browser.isSearching && browser.results.hits.count == 2 }
        XCTAssertTrue(browser.results.hits.allSatisfy { $0.preview.isEmpty })
        browser.query = "needle"
        try await waitUntil { !browser.isSearching && browser.results.hits.count == 3 }
        XCTAssertEqual(browser.results.hits.first { $0.path == both.path }?.line, 1)
        XCTAssertEqual(browser.results.hits.first { $0.path == both.path }?.preview, "")
    }

    func testArrowKeysMoveThroughResultsInDisplayOrder() async throws {
        _ = NSApplication.shared
        let root = try root()
        let name = root.appendingPathComponent("needle.kt")
        let content = root.appendingPathComponent("Other.kt")
        try "unrelated".write(to: name, atomically: true, encoding: .utf8)
        try "needle".write(to: content, atomically: true, encoding: .utf8)
        let browser = SourceBrowser()
        browser.configure(roots: [root.path])
        browser.query = "needle"
        browser.show(inBackground: true)
        defer { browser.window?.close() }
        try await waitUntil { !browser.isSearching && !browser.areResultsStale && browser.results.hits.count == 2 }
        let ordered = browser.orderedHits
        XCTAssertEqual(ordered.map(\.path), [name.path, content.path])
        XCTAssertNil(browser.selectedHitID)

        func event(_ keyCode: UInt16, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: browser.window?.windowNumber ?? 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode))
        }
        // No prior selection: Down starts at the first row, Up at the last.
        XCTAssertTrue(browser.handleArrowKey(try event(125)))
        XCTAssertEqual(browser.path, name.path)
        XCTAssertEqual(browser.selectedHitID, ordered[0].id)
        XCTAssertTrue(browser.handleArrowKey(try event(125)))
        XCTAssertEqual(browser.path, content.path)
        XCTAssertEqual(browser.selectedHitID, ordered[1].id)
        // Boundaries do not wrap.
        XCTAssertTrue(browser.handleArrowKey(try event(125)))
        XCTAssertEqual(browser.path, content.path)
        XCTAssertTrue(browser.handleArrowKey(try event(126)))
        XCTAssertEqual(browser.path, name.path)
        XCTAssertTrue(browser.handleArrowKey(try event(126)))
        XCTAssertEqual(browser.path, name.path)
        // Modified arrows stay with text editing and scrolling.
        XCTAssertFalse(browser.handleArrowKey(try event(125, flags: [.command])))
        XCTAssertFalse(browser.handleArrowKey(try event(126, flags: [.shift])))
    }

    func testNativePreviewReadOnlySelectionJumpFindAndCopy() async throws {
        _ = NSApplication.shared
        let root = try root(base: URL(fileURLWithPath: "/tmp")), file = root.appendingPathComponent("Example.kt")
        let text = "val emoji = \"😀\"\nval title = \"你好\"\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        let browser = SourceBrowser()
        browser.configure(roots: [root.path])
        browser.query = "Example"
        browser.open(path: file.path, line: 2, inBackground: true)
        defer { browser.window?.close() }
        try await waitUntil { browser.preview?.string == text }
        let view = try XCTUnwrap(browser.preview)
        XCTAssertFalse(view.isEditable)
        XCTAssertTrue(view.isSelectable)
        XCTAssertEqual(view.selectedRange(), SourceHighlight.lineRange(text, line: 2))
        XCTAssertTrue(view.enclosingScrollView?.rulersVisible == true)
        // Use a private pasteboard, never overwrite the user's clipboard.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(view.writeSelection(to: pasteboard, types: view.writablePasteboardTypes))
        XCTAssertEqual(pasteboard.string(forType: .string), "val title = \"你好\"\n")
        browser.findInFile()
        XCTAssertTrue(view.enclosingScrollView?.isFindBarVisible == true)
        XCTAssertFalse(browser.tokens.isEmpty)
        XCTAssertGreaterThan(view.frame.height, 0)
        if let path = ProcessInfo.processInfo.environment["ADBY_SOURCE_PREVIEW_SCREENSHOT"] {
            try await waitUntil { browser.results.hits.count == 1 }
            let host = try XCTUnwrap(browser.window?.contentView)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try reviewFixturePNG(bitmap).write(to: URL(fileURLWithPath: path))
        }
    }

    func testPreviewProtectsOversizedBinaryAndPathologicalLines() async throws {
        let root = try root(), browser = SourceBrowser()
        browser.configure(roots: [root.path])
        defer { browser.window?.close() }
        for (name, text) in [("large.kt", String(repeating: "x", count: 1_048_577)),
                             ("binary.kt", "a\u{0}b"),
                             ("long.kt", String(repeating: "x", count: 16_385)),
                             ("lines.kt", String(repeating: "\n", count: 20_001))] {
            let file = root.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            browser.open(path: file.path, inBackground: true)
            try await waitUntil { !browser.previewStatus.isEmpty && browser.previewStatus != L("Loading…") }
            XCTAssertTrue(browser.text.isEmpty, name)
        }
    }

    func testLargestSupportedPreviewAndHighlightBoundary() async throws {
        let root = try root(), file = root.appendingPathComponent("Worst.kt")
        // 16,384 source lines, exactly 1 MiB; launch-to-render includes first-call work.
        let line = "val item = \"" + String(repeating: "x", count: 49) + "\"\n"
        XCTAssertEqual(line.utf8.count, 63)
        let text = String(repeating: line + " ", count: 16_384)
        XCTAssertEqual(text.utf8.count, ProjectSources.maximumFileBytes)
        try text.write(to: file, atomically: true, encoding: .utf8)
        let browser = SourceBrowser()
        defer { browser.window?.close() }
        let start = Date()
        browser.open(path: file.path, line: 16_384, inBackground: true)
        try await waitUntil { browser.preview?.string == text }
        XCTAssertTrue(browser.tokens.isEmpty)
        XCTAssertEqual(browser.preview?.selectedRange(), SourceHighlight.lineRange(text, line: 16_384))
        print("Source preview 1 MiB first render: \(Date().timeIntervalSince(start)) seconds")
        let dense = String(repeating: "val x = \"xxxxx\"\n", count: 16_384)
        XCTAssertEqual(dense.utf8.count, SourceHighlight.maximumBytes)
        let highlightStart = Date()
        try dense.write(to: file, atomically: true, encoding: .utf8)
        browser.open(path: file.path, line: 16_384, inBackground: true)
        try await waitUntil { browser.preview?.string == dense }
        XCTAssertFalse(browser.tokens.isEmpty)
        print("Source highlight 256 KiB native render: \(browser.tokens.count) tokens, \(Date().timeIntervalSince(highlightStart)) seconds")
    }
}
#endif
