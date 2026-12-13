#if os(macOS)
import AppKit
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class KeyboardShortcutsTests: XCTestCase {
    private func preferences() -> UserDefaults {
        let name = "ShortcutTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func window() -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func event(_ window: NSWindow, key: String = "b", flags: NSEvent.ModifierFlags = .command,
                       repeatKey: Bool = false, keyCode: UInt16? = nil) -> NSEvent {
        let codes: [String: UInt16] = ["b": 11, "s": 1, "m": 46]
        let code = keyCode ?? codes[key] ?? 11
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: key,
                        charactersIgnoringModifiers: key, isARepeat: repeatKey, keyCode: code)!
    }

    func testShiftedDigitsAndExtraModifiersUseTheBaseKey() {
        let window = window()
        defer { window.close() }
        let shifted = AppShortcut(event: event(window, key: "!", flags: [.command, .shift], keyCode: 18))
        XCTAssertEqual(shifted, AppShortcut(key: "1", flags: [.command, .shift]))
        XCTAssertTrue(shifted.isValid)
        XCTAssertEqual(AppShortcut(event: event(window, flags: [.command, .control, .option, .shift])),
                       AppShortcut(key: "b", flags: [.command, .control, .option, .shift]))
    }

    func testPersistenceClearRestoreAndConflicts() {
        let defaults = preferences()
        let shortcuts = KeyboardShortcuts(preferences: defaults)
        let build = AppShortcut(key: "B", flags: .command)
        XCTAssertEqual(shortcuts.bindings, KeyboardShortcuts.defaults)
        XCTAssertTrue(shortcuts.set(build, for: "action:build"))
        XCTAssertFalse(shortcuts.set(build, for: "action:build-install"))
        XCTAssertFalse(shortcuts.set(AppShortcut(key: "c", flags: .command), for: "mirror"))
        XCTAssertFalse(shortcuts.set(AppShortcut(key: "b", flags: .control), for: "mirror"))
        XCTAssertEqual(KeyboardShortcuts(preferences: defaults).bindings["action:build"], build)
        shortcuts.clear("screenshot")
        XCTAssertNil(KeyboardShortcuts(preferences: defaults).bindings["screenshot"])
        shortcuts.restoreDefaults()
        XCTAssertEqual(KeyboardShortcuts(preferences: defaults).bindings, KeyboardShortcuts.defaults)
    }

    func testSourceSearchMigrationPreservesClearedLegacyAndNewBindings() throws {
        let defaults = preferences()
        // An empty legacy dictionary means the user explicitly cleared screenshot.
        defaults.set(try JSONEncoder().encode([String: AppShortcut]()), forKey: KeyboardShortcuts.legacyStorageKey)
        let migrated = KeyboardShortcuts(preferences: defaults)
        XCTAssertNil(migrated.bindings["screenshot"])
        XCTAssertEqual(migrated.bindings["sourceSearch"], AppShortcut(key: "o", flags: .command))
        XCTAssertFalse(migrated.set(AppShortcut(key: "o", flags: .command), for: "mirror"))
        migrated.clear("sourceSearch")
        XCTAssertNil(KeyboardShortcuts(preferences: defaults).bindings["sourceSearch"])
        XCTAssertTrue(migrated.set(AppShortcut(key: "o", flags: .command), for: "mirror"))
        XCTAssertEqual(KeyboardShortcuts(preferences: defaults).bindings["mirror"], AppShortcut(key: "o", flags: .command))
    }

    func testOnlyActiveKeyWindowDispatchesAndRepeatsDoNotExecute() {
        let shortcuts = KeyboardShortcuts(preferences: preferences())
        let first = window(), second = window()
        defer { first.close(); second.close() }
        XCTAssertTrue(shortcuts.set(AppShortcut(key: "b", flags: .command), for: "action:build"))
        var calls = 0
        let commands = [ShortcutCommand(id: "action:build", title: "Build") { calls += 1 }]
        let key = event(first)
        XCTAssertFalse(shortcuts.handle(key, isActive: false, keyWindow: first, modalWindow: nil, commands: commands))
        XCTAssertFalse(shortcuts.handle(key, isActive: true, keyWindow: nil, modalWindow: nil, commands: commands))
        XCTAssertFalse(shortcuts.handle(key, isActive: true, keyWindow: second, modalWindow: nil, commands: commands))
        XCTAssertFalse(shortcuts.handle(key, isActive: true, keyWindow: first, modalWindow: second, commands: commands))
        XCTAssertFalse(shortcuts.handle(event(first, flags: .control), isActive: true, keyWindow: first,
                                       modalWindow: nil, commands: commands))
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(shortcuts.handle(key, isActive: true, keyWindow: first, modalWindow: nil, commands: commands))
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(shortcuts.handle(event(first, repeatKey: true), isActive: true, keyWindow: first,
                                      modalWindow: nil, commands: commands))
        var disabled = commands[0]
        disabled.enabled = false
        XCTAssertTrue(shortcuts.handle(key, isActive: true, keyWindow: first, modalWindow: nil, commands: [disabled]))
        XCTAssertEqual(calls, 1)
        // A binding for an action absent from the current project must not execute.
        XCTAssertFalse(shortcuts.handle(key, isActive: true, keyWindow: first, modalWindow: nil, commands: []))
    }

    func testRecordingConsumesShortcutWithoutExecutingAndEscapeCancels() {
        let shortcuts = KeyboardShortcuts(preferences: preferences())
        let window = window()
        defer { window.close() }
        var calls = 0
        let commands = [ShortcutCommand(id: "screenshot", title: "Screenshot") { calls += 1 }]
        shortcuts.record("mirror", window: window)
        XCTAssertTrue(shortcuts.handle(event(window, key: "s", flags: [.command, .shift]),
                                      isActive: true, keyWindow: window, modalWindow: nil, commands: commands))
        XCTAssertNotNil(shortcuts.error)
        XCTAssertEqual(shortcuts.recordingID, "mirror")
        XCTAssertTrue(shortcuts.handle(event(window), isActive: true, keyWindow: window,
                                      modalWindow: nil, commands: commands))
        XCTAssertNil(shortcuts.recordingID)
        XCTAssertEqual(shortcuts.bindings["mirror"], AppShortcut(key: "b", flags: .command))
        XCTAssertEqual(calls, 0)
        shortcuts.record("mirror", window: window)
        XCTAssertTrue(shortcuts.handle(event(window, key: "\u{1b}", flags: [], keyCode: 53),
                                      isActive: true, keyWindow: window, modalWindow: nil, commands: commands))
        XCTAssertNil(shortcuts.recordingID)
        XCTAssertEqual(shortcuts.bindings["mirror"]?.key, "b")
    }

    func testCorruptPreferencesAndInvalidStoredBindings() throws {
        let defaults = preferences()
        defaults.set(Data("not JSON".utf8), forKey: KeyboardShortcuts.storageKey)
        XCTAssertEqual(KeyboardShortcuts(preferences: defaults).bindings, KeyboardShortcuts.defaults)
        let invalid = ["invalid": AppShortcut(key: "x", flags: []),
                       "reserved": AppShortcut(key: "c", flags: .command)]
        defaults.set(try JSONEncoder().encode(invalid), forKey: KeyboardShortcuts.storageKey)
        XCTAssertTrue(KeyboardShortcuts(preferences: defaults).bindings.isEmpty)
    }

    func testInstalledMonitorRejectsInactiveAppAndCancelsRecordingOnFocusLoss() throws {
        let shortcuts = KeyboardShortcuts(preferences: preferences())
        let window = window()
        defer { window.close() }
        // SwiftPM's component-test host is not a foreground application.
        // Do not steal the user's focus to run this check.
        try XCTSkipIf(NSApp.isActive, "This check requires an inactive test host.")
        var calls = 0
        shortcuts.set(AppShortcut(key: "b", flags: .command), for: "action:build")
        shortcuts.install { [ShortcutCommand(id: "action:build", title: "Build") { calls += 1 }] }
        shortcuts.install { [] }
        NSApp.sendEvent(event(window))
        XCTAssertEqual(calls, 0)
        shortcuts.record("mirror", window: window)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertNil(shortcuts.recordingID)
    }

    func testCommandCatalogUsesExistingAvailabilityAndInspectorAction() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AdbyModel(reviewRepository: ReviewRepository(root: root),
                              defaults: preferences(), monitorsDevices: false)
        var inspectorOpened = false
        let commands = model.shortcutCommands { inspectorOpened = true }
        for id in ["action:build", "action:build-install", "screenshot", "stopScript"] {
            XCTAssertFalse(try XCTUnwrap(commands.first { $0.id == id }).enabled, id)
        }
        // The mirror column can be shown before a device connects; the session starts once one is online.
        let mirror = try XCTUnwrap(commands.first { $0.id == "mirror" })
        XCTAssertTrue(mirror.enabled)
        mirror.perform()
        XCTAssertTrue(model.mirrorVisible)
        XCTAssertFalse(model.mirror.isActive, "No session without an online device")
        XCTAssertEqual(model.shortcutCommands {}.first { $0.id == "mirror" }?.title, L("Hide Mirror"))
        let inspector = try XCTUnwrap(commands.first { $0.id == "inspector" })
        XCTAssertTrue(inspector.enabled)
        inspector.perform()
        XCTAssertTrue(inspectorOpened)
        XCTAssertTrue(try XCTUnwrap(commands.first { $0.id == "refreshDevices" }).enabled)
    }
}
#endif
