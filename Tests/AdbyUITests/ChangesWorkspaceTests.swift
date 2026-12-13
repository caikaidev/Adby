#if os(macOS)
import AppKit
import SwiftUI
import SwiftTerm
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class ChangesWorkspaceTests: XCTestCase {
    private func repository(_ name: String) throws -> URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("adby-changes-" + UUID().uuidString)
        let root = base.appendingPathComponent("ExampleProject")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        var result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "init", "-q"],
                                       environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "config", "user.email", "test@example.com"],
                                   environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "config", "user.name", "Adby Tests"],
                                   environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        try "val title = \"Example\"\nval count = 2\n".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        return root
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Operation timed out")
    }

    func testChangesSelectionRefreshAndProjectIsolation() async throws {
        let a = try repository("First.kt"), b = try repository("Second.kt")
        let model = ChangesModel()
        model.configure(roots: [a.path], active: true)
        try await waitUntil { !model.loading && !model.loadingPreview && model.selected != nil }
        XCTAssertEqual(model.selected?.path, "First.kt")
        XCTAssertEqual(model.preview.rows.count, 2)
        XCTAssertEqual(model.changeCount, 1)
        model.refresh()
        model.configure(roots: [b.path], active: true)
        try await waitUntil { !model.loading && !model.loadingPreview && model.selected?.path == "Second.kt" }
        model.configure(roots: [b.path], active: false)
        try "changed\n".write(to: b.appendingPathComponent("Second.kt"), atomically: true, encoding: .utf8)
        model.refresh()
        XCTAssertFalse(model.loading)
        model.configure(roots: [b.path], active: true)
        try await waitUntil { !model.loading && !model.loadingPreview && model.preview.rows.first?.newText == "changed" }
        try FileManager.default.removeItem(at: b.appendingPathComponent("Second.kt"))
        model.refresh()
        try await waitUntil { !model.loading && model.selected == nil }
        XCTAssertTrue(model.preview.rows.isEmpty)
        XCTAssertTrue(model.isClean)
        model.cancel()
    }

    /// The continuous review column asks for one file at a time and caches it
    /// by entry id; the single-selection preview stays independent of it.
    func testContinuousReviewLoadsEachVisibleFilePreview() async throws {
        let root = try repository("First.kt")
        try "second\n".write(to: root.appendingPathComponent("Second.kt"), atomically: true, encoding: .utf8)
        let model = ChangesModel()
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading && model.snapshot.entries.count == 2 }
        let entries = model.snapshot.entries
        for entry in entries { model.requestFilePreview(entry) }
        try await waitUntil { model.filePreviews.count == entries.count }
        for entry in entries {
            let preview = try XCTUnwrap(model.filePreviews[entry.id])
            XCTAssertTrue(preview.notice.isEmpty)
            XCTAssertFalse(preview.rows.isEmpty)
        }
        XCTAssertNil(model.filePreviews["missing"], "Unknown ids must not get a preview")
        model.cancel()
        XCTAssertTrue(model.filePreviews.isEmpty)
    }

    /// A -> B -> A must restore the file and hunk anchor per checkout instead
    /// of always jumping back to the first entry.
    func testSelectionAndHunkAreRestoredPerCheckout() async throws {
        let a = try repository("A.kt"), b = try repository("B.kt")
        try "second\n".write(to: a.appendingPathComponent("Second.kt"), atomically: true, encoding: .utf8)
        let model = ChangesModel()
        model.configure(roots: [a.path], active: true)
        try await waitUntil { !model.loading && model.selected != nil }
        let second = try XCTUnwrap(model.snapshot.entries.first { $0.path == "Second.kt" })
        model.select(second)
        try await waitUntil { !model.loadingPreview }
        model.hunk = 2
        model.configure(roots: [b.path], active: true)
        try await waitUntil { !model.loading && model.selected?.path == "B.kt" }
        model.configure(roots: [a.path], active: true)
        try await waitUntil { !model.loading && model.selected?.path == "Second.kt" }
        XCTAssertEqual(model.hunk, 2)
        model.cancel()
    }

    func testGeometryAcrossModesAndDocks() {
        for size in [CGSize(width: 676, height: 560), CGSize(width: 900, height: 640), CGSize(width: 1236, height: 800)] {
            for dock in LogcatDock.allCases {
                for logs in [false, true] {
                    for mode in WorkspaceViewMode.allCases {
                        for fraction in [-1.0, 0.32, 0.65, 2.0, .nan] {
                            let frames = WorkspaceFrames(size: size, mode: mode, fallbackMode: .terminal,
                                                         showLogcat: logs, dock: dock, logFraction: fraction,
                                                         splitRatio: fraction)
                            let bounds = CGRect(origin: .zero, size: size)
                            for rect in [frames.terminal, frames.changes, frames.logcat] where !rect.isEmpty {
                                XCTAssertTrue(bounds.contains(rect), "\(mode) \(dock) \(size) \(rect)")
                            }
                            XCTAssertTrue(frames.terminal.intersection(frames.logcat).isEmpty)
                            if frames.mode != .changes {
                                XCTAssertTrue(frames.terminal.intersection(frames.changes).isEmpty)
                            }
                            XCTAssertTrue(frames.changes.intersection(frames.logcat).isEmpty)
                            if mode == .split, size.width < WorkspaceFrames.minimumSplitContentWidth {
                                XCTAssertNotEqual(frames.mode, .split, "Narrow windows fall back to an exclusive view")
                            }
                            if frames.mode == .split {
                                XCTAssertGreaterThanOrEqual(frames.terminal.width, WorkspaceFrames.minimumSplitPaneWidth - 1)
                                XCTAssertGreaterThanOrEqual(frames.changes.width, WorkspaceFrames.minimumSplitPaneWidth - 1)
                            }
                        }
                    }
                }
            }
        }
    }

    func testNarrowChangesUseSelectorAndSplitNeedsAWideWindow() {
        let narrow = WorkspaceFrames(size: CGSize(width: 675, height: 700), mode: .changes,
                                     fallbackMode: .terminal, showLogcat: false, dock: .bottom, logFraction: 0.32)
        XCTAssertFalse(narrow.showsChangesFileList)
        let splitNarrow = WorkspaceFrames(size: CGSize(width: 900, height: 700), mode: .split,
                                          fallbackMode: .changes, showLogcat: false, dock: .bottom, logFraction: 0.32)
        XCTAssertEqual(splitNarrow.mode, .changes)
        XCTAssertTrue(splitNarrow.splitUnavailable)
        let splitWide = WorkspaceFrames(size: CGSize(width: 1250, height: 700), mode: .split,
                                         fallbackMode: .terminal, showLogcat: false, dock: .bottom, logFraction: 0.32)
        XCTAssertEqual(splitWide.mode, .split)
        XCTAssertFalse(splitWide.showsChangesFileList)
        XCTAssertEqual(splitWide.changes.width + splitWide.terminal.width + WorkspaceFrames.splitDividerWidth,
                       splitWide.terminal.width + splitWide.changes.width + 8)
    }

    /// The mirror and the diff take turns in the right-hand region; choosing
    /// Changes must put the diff beside the terminal, or in its exclusive view
    /// when the window is too narrow for split.
    func testShowChangesKeepsTheTerminalBesideTheDiff() throws {
        let suite = "WorkspacePreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = WorkspacePreferences(defaults: defaults)
        preferences.load(projectPath: "/tmp/Project")
        XCTAssertEqual(preferences.mode, .terminal)
        preferences.showChanges()
        XCTAssertEqual(preferences.mode, .split)
        XCTAssertEqual(preferences.lastExclusive, .changes)
        let narrow = WorkspaceFrames(size: CGSize(width: 900, height: 700), mode: preferences.mode,
                                      fallbackMode: preferences.lastExclusive, showLogcat: false,
                                      dock: .bottom, logFraction: 0.32)
        XCTAssertEqual(narrow.mode, .changes)
        let wide = WorkspaceFrames(size: CGSize(width: 1400, height: 700), mode: preferences.mode,
                                    fallbackMode: preferences.lastExclusive, showLogcat: false,
                                    dock: .bottom, logFraction: 0.32)
        XCTAssertEqual(wide.mode, .split)

        preferences.mode = .changes
        preferences.showChanges()
        XCTAssertEqual(preferences.mode, .split, "Changes is the side-by-side view, including a restored exclusive one")
    }

    /// A project saved on the old exclusive Changes page opens as the
    /// side-by-side review instead of full screen.
    func testExclusiveChangesMigratesToTheSideBySideReview() throws {
        let suite = "WorkspacePreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let path = "/tmp/Project"
        defaults.set("changes", forKey: "adby.layout.\(WorkspacePreferences.key(for: path)).mode")
        let preferences = WorkspacePreferences(defaults: defaults)
        preferences.load(projectPath: path)
        XCTAssertEqual(preferences.mode, .split)
    }

    func testPreferencesArePerProjectAndRestored() throws {
        let suite = "WorkspacePreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = WorkspacePreferences(defaults: defaults)
        preferences.load(projectPath: "/tmp/ProjectA")
        preferences.mode = .split
        preferences.changesListWidth = 280
        preferences.load(projectPath: "/tmp/ProjectB")
        XCTAssertEqual(preferences.mode, .terminal)
        preferences.load(projectPath: "/tmp/ProjectA")
        XCTAssertEqual(preferences.mode, .split)
        XCTAssertEqual(preferences.changesListWidth, 280, accuracy: 0.1)
        preferences.mode = .split
        preferences.lastExclusive = .changes
        preferences.splitRatio = 0.62
        preferences.load(projectPath: "/tmp/ProjectB")
        preferences.load(projectPath: "/tmp/ProjectA")
        XCTAssertEqual(preferences.mode, .split)
        XCTAssertEqual(preferences.lastExclusive, .changes)
        XCTAssertEqual(preferences.splitRatio, 0.62, accuracy: 0.001)
    }

    private final class ProbeStore { var views: [String: NSView] = [:]; var creations = 0 }
    private struct Probe: NSViewRepresentable {
        let name: String
        let store: ProbeStore
        func makeNSView(context: Context) -> NSView {
            let view = NSTextField(string: name)
            store.views[name] = view; store.creations += 1
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {}
    }
    private final class LayoutState: ObservableObject {
        @Published var mode = WorkspaceViewMode.terminal
        @Published var fallback = WorkspaceViewMode.terminal
        @Published var logs = true
        @Published var dock = LogcatDock.bottom
        @Published var mirror = false
        @Published var inspecting = false
        @Published var splitRatio = 0.5
    }
    private struct Harness: View {
        @ObservedObject var state: LayoutState
        let store: ProbeStore
        var body: some View {
            WorkspacePanes(mode: state.mode, fallbackMode: state.fallback, showLogcat: state.logs, dock: state.dock,
                           showMirror: state.mirror, inspecting: state.inspecting,
                           splitRatio: $state.splitRatio,
                           terminal: Probe(name: "terminal", store: store),
                           changes: Probe(name: "changes", store: store),
                           logs: Probe(name: "logs", store: store)) { _ in Probe(name: "mirror", store: store) }
        }
    }

    func testNativePaneIdentitySurvivesModeAndDockChanges() async throws {
        _ = NSApplication.shared
        let store = ProbeStore(), state = LayoutState()
        let host = NSHostingView(rootView: Harness(state: state, store: store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1250, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host; window.orderBack(nil)
        defer { window.close() }
        try await waitUntil { store.creations == 4 }
        let original = store.views
        for dock in LogcatDock.allCases {
            state.dock = dock
            for mode in WorkspaceViewMode.allCases {
                state.mode = mode
                for visible in [false, true] {
                    state.logs = visible
                    try await Task.sleep(for: .milliseconds(20))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(store.creations, 4)
                    for key in original.keys { XCTAssertTrue(store.views[key] === original[key]) }
                    if visible { XCTAssertGreaterThan(store.views["logs"]?.frame.width ?? 0, 1) }
                }
            }
        }
        state.dock = .bottom; state.logs = false
        for (mirror, inspecting) in [(true, false), (true, true), (true, false), (false, false)] {
            state.mirror = mirror; state.inspecting = inspecting
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(store.creations, 4, "The mirror column is never recreated")
            for key in original.keys { XCTAssertTrue(store.views[key] === original[key]) }
        }
    }

    func testInlineChangesPanelRendersAndCommitScopeStaysNarrow() async throws {
        _ = NSApplication.shared
        let root = try repository("Example.kt")
        try "base\n".write(to: root.appendingPathComponent("Staged.kt"), atomically: true, encoding: .utf8)
        var result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "add", "."],
                                       environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "commit", "-m", "base"],
                                   environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        try "changed staged\n".write(to: root.appendingPathComponent("Staged.kt"), atomically: true, encoding: .utf8)
        result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "add", "Staged.kt"],
                                   environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        try "changed\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)

        let model = ChangesModel()
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading && !model.loadingPreview && !model.snapshot.entries.isEmpty }
        model.setAllChecked(false)
        model.setChecked(true, entry: try XCTUnwrap(model.snapshot.entries.first { $0.path == "Example.kt" }))
        XCTAssertTrue(model.hasStagedOutsideSelection)
        XCTAssertFalse(model.canCommit)
        model.commitMessage = "scope: one file"
        XCTAssertTrue(model.canCommit)
        // Actual Git writes are covered by GitActionsTests; the model check here
        // is that the form keeps the narrowed selection and names staged files
        // outside it instead of silently widening the commit.
        XCTAssertEqual(model.checkedPaths, ["Example.kt"])
        XCTAssertTrue(model.hasStagedOutsideSelection)

        let width = Binding.constant(240.0)
        let host = NSHostingView(rootView: ChangesPanel(
            model: model, mode: .listAndDiff, visible: true, checkoutName: "main",
            changesListWidth: width, onExitTerminal: {}, onNewWorktree: {})
            .frame(width: 1000, height: 650))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderBack(nil)
        defer { window.close(); model.cancel() }
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.height, 0)
    }

    func testDiffNavigationStaysInsideRepository() async throws {
        let root = try repository("A.kt")
        try "before\n".write(to: root.appendingPathComponent("B.kt"), atomically: true, encoding: .utf8)
        let result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "add", "."],
                                       environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        try "after\n".write(to: root.appendingPathComponent("A.kt"), atomically: true, encoding: .utf8)
        try "last\n".write(to: root.appendingPathComponent("C.kt"), atomically: true, encoding: .utf8)
        let model = ChangesModel()
        defer { model.cancel() }
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading && model.selected != nil }
        let expected = ["unstaged:A.kt", "staged:A.kt", "staged:B.kt", "untracked:C.kt"]
        let entries = model.snapshot.entries.filter { $0.repository == model.repository }
        XCTAssertEqual(entries.map { $0.area.rawValue + ":" + $0.path }, expected)
        model.select(try XCTUnwrap(entries.first))
        model.moveDiff(by: -1)
        XCTAssertEqual(model.selected?.id, entries.first?.id)
        for entry in entries.dropFirst() {
            model.moveDiff(by: 1)
            XCTAssertEqual(model.selected?.id, entry.id)
        }
        model.moveDiff(by: 1)
        XCTAssertEqual(model.selected?.id, entries.last?.id, "Do not wrap or cross repositories")
        try await waitUntil { !model.loadingPreview }
        XCTAssertEqual(model.preview.rows.first?.newText, "last")
    }


    /// The commit message must be an inline field in the Changes pane: it was a
    /// popover whose content inherited `disabled` from its anchor button while a
    /// refresh ran, and it did not exist at all in the compact/split layout.
    func testCommitMessageIsInlineEditableInEveryLayout() async throws {
        _ = NSApplication.shared
        let root = try repository("A.kt")
        let model = ChangesModel()
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading && !model.loadingPreview && model.selected != nil }
        model.setAllChecked(true)
        XCTAssertFalse(model.checkedPaths.isEmpty)

        for mode in [ChangesPanel.Presentation.listAndDiff, .diffOnly] {
            model.commitMessage = ""
            let host = NSHostingView(rootView: ChangesPanel(
                model: model, mode: mode, visible: true, checkoutName: "ExampleProject",
                changesListWidth: .constant(320), onExitTerminal: {}, onNewWorktree: {}))
            host.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderBack(nil)

            var field: NSTextField?
            for _ in 0..<200 {
                host.layoutSubtreeIfNeeded()
                field = Self.editableTextField(in: host)
                if field != nil { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let textField = try XCTUnwrap(field, "no inline commit field in \(mode)")
            XCTAssertTrue(window.makeFirstResponder(textField), "commit field cannot take focus in \(mode)")
            textField.currentEditor()?.insertText("test: inline in \(mode)")
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(model.commitMessage, "test: inline in \(mode)")
            window.close()
        }
        model.cancel()
    }

    /// A collapsed review (or one whose diffs are short) used to float in the
    /// middle of the pane: the scroller pinned its width but not its height, so
    /// blank space appeared above the first file section. Short content must
    /// still fill the viewport and start at the top.
    func testContinuousReviewPinsSectionsToTheTop() async throws {
        _ = NSApplication.shared
        let root = try repository("Tiny.kt")
        var result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "add", "."],
                                       environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        result = CommandRunner.run("/usr/bin/git", ["-C", root.path, "commit", "-m", "base"],
                                   environment: ProcessInfo.processInfo.environment, timeout: 5)
        XCTAssertEqual(result.0, 0)
        try "val count = 3\n".write(to: root.appendingPathComponent("Tiny.kt"),
                                    atomically: true, encoding: .utf8)

        let model = ChangesModel()
        model.configure(roots: [root.path], active: true)
        defer { model.cancel() }
        try await waitUntil { !model.loading && !model.snapshot.entries.isEmpty }

        let host = NSHostingView(rootView: ChangesPanel(
            model: model, mode: .diffOnly, visible: true, checkoutName: "ExampleProject",
            changesListWidth: .constant(240), onExitTerminal: {}, onNewWorktree: {}))
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderBack(nil)
        defer { window.close() }
        var scroll: NSScrollView?
        for _ in 0..<200 {
            host.layoutSubtreeIfNeeded()
            scroll = Self.reviewScrollView(in: host)
            if let scroll, scroll.documentView != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let scroller = try XCTUnwrap(scroll)
        let document = try XCTUnwrap(scroller.documentView)
        XCTAssertEqual(document.frame.minY, 0, accuracy: 1,
                       "The first review section must start at the top of the pane")
        XCTAssertGreaterThanOrEqual(document.frame.height, scroller.contentView.bounds.height - 1,
                                    "Short review content must still fill the viewport so it cannot float")
    }

    private static func reviewScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
        for subview in view.subviews {
            if let found = reviewScrollView(in: subview) { return found }
        }
        return nil
    }

    /// The split review column and the narrow exclusive header expose the same
    /// per-file commit checkbox as the wide file list. SwiftUI draws its own
    /// controls (no AppKit subviews to drive from a test host), so the check
    /// goes through the exact Binding those checkboxes hold: flipping it must
    /// narrow the commit scope instead of forcing "Select all". Both layouts
    /// carrying the checkbox must also lay out.
    func testReviewAndCompactHeadersOfferPerFileCommitCheckboxes() async throws {
        _ = NSApplication.shared
        let root = try repository("A.kt")
        try "second\n".write(to: root.appendingPathComponent("B.kt"), atomically: true, encoding: .utf8)
        let model = ChangesModel()
        defer { model.cancel() }
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading && model.snapshot.entries.count == 2 }
        let a = try XCTUnwrap(model.snapshot.entries.first { $0.path == "A.kt" })
        let b = try XCTUnwrap(model.snapshot.entries.first { $0.path == "B.kt" })

        model.setAllChecked(false)
        let binding = FileCommitCheckbox.commitBinding(model, a)
        XCTAssertFalse(binding.wrappedValue)
        binding.wrappedValue = true
        XCTAssertEqual(model.checkedPaths, ["A.kt"])
        XCTAssertFalse(model.allFilesChecked, "checking one file must narrow the scope, not widen it")
        binding.wrappedValue = false
        XCTAssertTrue(model.checkedPaths.isEmpty)
        FileCommitCheckbox.commitBinding(model, b).wrappedValue = true
        XCTAssertEqual(model.checkedPaths, ["B.kt"])
        FileCommitCheckbox.commitBinding(model, b).wrappedValue = false
        XCTAssertTrue(model.checkedPaths.isEmpty)

        // The layouts that carry the checkbox must lay out: the split review
        // column and the narrow exclusive header.
        for (mode, size) in [(ChangesPanel.Presentation.diffOnly, CGSize(width: 1200, height: 800)),
                              (ChangesPanel.Presentation.listAndDiff, CGSize(width: 660, height: 700))] {
            let host = NSHostingView(rootView: ChangesPanel(
                model: model, mode: mode, visible: true, checkoutName: "ExampleProject",
                changesListWidth: .constant(240), onExitTerminal: {}, onNewWorktree: {})
                .frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 0, "panel with the checkbox must lay out in \(mode)")
            window.close()
        }
    }

    private static func editableTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, !field.isHidden, field.isEnabled {
            return field
        }
        for subview in view.subviews {
            if let found = editableTextField(in: subview) { return found }
        }
        return nil
    }

    /// Exercise native content and command dispatch without moving the user's
    /// desktop into a new Space during an automated test.
    private final class FullscreenProbeWindow: NSWindow {
        var fullscreenRequests = 0
        override func toggleFullScreen(_ sender: Any?) { fullscreenRequests += 1 }
        override func makeKeyAndOrderFront(_ sender: Any?) { orderBack(sender) }
    }

    func testDiffFullscreenCanOpenFromInlineAndRestore() async throws {
        _ = NSApplication.shared
        let root = try repository("A.kt")
        try "second\n".write(to: root.appendingPathComponent("B.kt"), atomically: true, encoding: .utf8)
        let fullscreen = DiffFullscreenController(makeWindow: {
            FullscreenProbeWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        })
        let model = ChangesModel()
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading && model.selected != nil }
        let host = NSHostingView(rootView: Color.clear.frame(width: 1000, height: 700))
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false; parent.contentView = host; parent.orderBack(nil)
        defer { fullscreen.close(); model.cancel(); parent.close() }
        fullscreen.sourceWindow = parent
        fullscreen.hunk = 1
        fullscreen.present(model: model)
        let expanded = try XCTUnwrap(fullscreen.window as? FullscreenProbeWindow)
        XCTAssertEqual(expanded.fullscreenRequests, 1)
        fullscreen.present(model: model)
        XCTAssertTrue(fullscreen.window === expanded)
        fullscreen.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: expanded))
        XCTAssertFalse(fullscreen.transitioning)
        fullscreen.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: expanded))
        XCTAssertNil(fullscreen.window)
        XCTAssertNotNil(model.selected)
    }
}
#endif
