#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import AdbyCore
@testable import Adby

/// Renders the narrow workspace, the Keyboard Shortcuts window and the paused
/// Logcat list. Set ADBY_POLISH_SHOTS=<dir> to keep the rendered PNGs.
@MainActor
final class AcceptancePolishTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        let suite = "AcceptancePolishTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func model() throws -> AdbyModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return AdbyModel(reviewRepository: ReviewRepository(root: root.appendingPathComponent("reviews")),
                         defaults: try defaults(), monitorsDevices: false)
    }

    @discardableResult
    private func render<V: View>(_ view: V, size: NSSize, name: String) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let dir = ProcessInfo.processInfo.environment["ADBY_POLISH_SHOTS"] {
            try reviewFixturePNG(bitmap).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        return bitmap
    }

    func testNarrowSplitKeepsTheTerminalReachable() async throws {
        _ = NSApplication.shared
        let frames = WorkspaceFrames(size: CGSize(width: 900, height: 600), mode: .split, fallbackMode: .terminal,
                                     showLogcat: false, dock: .bottom, logFraction: 0.32)
        XCTAssertTrue(frames.splitUnavailable)
        XCTAssertEqual(frames.mode, .terminal, "A narrow split can show the terminal instead of the diff")

        let model = try model()
        let terminals = TerminalWorkspace(defaults: try defaults())
        defer { terminals.stopAll() }
        let layout = WorkspacePreferences(defaults: try defaults())
        layout.showChanges()
        XCTAssertEqual(layout.lastExclusive, .changes)
        let view = VStack(spacing: 0) {
            WorkspaceViewBar(layout: layout, changeCount: 3, onNewTerminal: {}, onNewWorktree: {},
                             onManageWorktrees: {}, onOpenWorktree: { _ in }, onPruneWorktrees: {})
            Divider()
            WorkspacePanes(mode: layout.mode, fallbackMode: layout.lastExclusive, showLogcat: false, dock: .bottom,
                           splitRatio: .constant(0.5),
                           terminal: Text(L("Terminal")).frame(maxWidth: .infinity, maxHeight: .infinity),
                           changes: Text(L("Changes")).frame(maxWidth: .infinity, maxHeight: .infinity),
                           logs: EmptyView()) { _ in EmptyView() }
                onSplitFallbackChange: { layout.splitFallbackActive = $0 }
        }
        .environmentObject(model)
        .environmentObject(terminals)
        .background(Theme.canvas)
        try await render(view, size: NSSize(width: 900, height: 240), name: "narrow-window.png")
        XCTAssertTrue(layout.splitFallbackActive, "The panes report the narrow fallback to the view bar")
        XCTAssertEqual(layout.mode, .split)
    }

    func testKeyboardShortcutsWindowShowsEveryRow() async throws {
        _ = NSApplication.shared
        let model = try model()
        let shortcuts = KeyboardShortcuts(preferences: try defaults())
        let view = KeyboardShortcutsView(shortcuts: shortcuts, model: model).environmentObject(LanguageSettings())
        let size = NSHostingView(rootView: view).fittingSize
        XCTAssertGreaterThanOrEqual(size.height, 250 + CGFloat(model.shortcutCommands(openInspector: {}).count) * 34 - 1)
        try await render(view, size: size, name: "keyboard-shortcuts.png")
    }

    func testPausedLogcatShowsEmptyState() async throws {
        _ = NSApplication.shared
        let model = try model()
        XCTAssertFalse(model.isLogcatRunning)
        try await render(LogcatPanel().environmentObject(model), size: NSSize(width: 760, height: 360),
                         name: "logcat-empty.png")
    }
}
#endif
