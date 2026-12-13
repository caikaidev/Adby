#if os(macOS)
import AppKit
import SwiftTerm
import XCTest
@testable import Adby

@MainActor
final class TerminalAppearanceTests: XCTestCase {
    private func assertRGB(_ color: NSColor, _ rgb: UInt32,
                           file: StaticString = #filePath, line: UInt = #line) throws {
        let value = try XCTUnwrap(color.usingColorSpace(.sRGB), file: file, line: line)
        XCTAssertEqual(value.redComponent, CGFloat((rgb >> 16) & 255) / 255, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(value.greenComponent, CGFloat((rgb >> 8) & 255) / 255, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(value.blueComponent, CGFloat(rgb & 255) / 255, accuracy: 0.001, file: file, line: line)
    }

    func testDarkTerminalDoesNotResolveAgainstLightDrawingContext() async throws {
        _ = NSApplication.shared
        let controller = EmbeddedTerminalController()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            controller.stop()
            try? FileManager.default.removeItem(at: home)
        }
        controller.container.appearance = NSAppearance(named: .darkAqua)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            controller.start(directory: home.path,
                             environment: ["SHELL": "/bin/sh", "HOME": home.path, "PATH": "/usr/bin:/bin"],
                             serial: "")
        }
        let terminal = try XCTUnwrap(controller.container.subviews.first as? LocalProcessTerminalView)
        XCTAssertTrue(Theme.isDark(terminal.effectiveAppearance))
        // SwiftTerm asynchronously echoes the RGB model colors back to its view.
        try await Task.sleep(nanoseconds: 100_000_000)
        try assertRGB(terminal.nativeBackgroundColor, 0x1F1E1D)
        try assertRGB(terminal.nativeForegroundColor, 0xF5F4EF)
    }

    func testContainerLayerUsesItsOwnAppearance() throws {
        _ = NSApplication.shared
        let container = ThemedContainerView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        for (name, opposite, rgb): (NSAppearance.Name, NSAppearance.Name, UInt32) in [
            (.darkAqua, .aqua, 0x1F1E1D), (.aqua, .darkAqua, 0xFBFAF6)
        ] {
            container.appearance = NSAppearance(named: name)
            NSAppearance(named: opposite)!.performAsCurrentDrawingAppearance { container.updateLayer() }
            try assertRGB(try XCTUnwrap(container.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))), rgb)
        }
    }

    func testAppearanceSwitchesAndHostRecreationPreserveShellAndColors() async throws {
        _ = NSApplication.shared
        let originalAppearance = NSApp.appearance
        let controller = EmbeddedTerminalController()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            controller.stop()
            window.close()
            NSApp.appearance = originalAppearance
            try? FileManager.default.removeItem(at: home)
        }
        Theme.applyAppearance("dark")
        window.contentView?.addSubview(controller.container)
        controller.start(directory: home.path,
                         environment: ["SHELL": "/bin/sh", "HOME": home.path, "PATH": "/usr/bin:/bin"], serial: "")
        let terminal = try XCTUnwrap(controller.container.subviews.first as? LocalProcessTerminalView)
        let pid = terminal.process.shellPid
        XCTAssertGreaterThan(pid, 0)

        for mode in ["light", "dark", "light", "dark", "system", "dark"] {
            NSAppearance(named: mode == "dark" ? .aqua : .darkAqua)!.performAsCurrentDrawingAppearance {
                Theme.applyAppearance(mode)
                // Language changes recreate the SwiftUI host, not the shell.
                controller.container.removeFromSuperview()
                let host = NSView(frame: window.contentView!.bounds)
                window.contentView = host
                host.addSubview(controller.container)
                terminal.font = NSFont.monospacedSystemFont(ofSize: mode == "dark" ? 18 : 13, weight: .regular)
                window.makeFirstResponder(terminal)
                window.makeFirstResponder(nil)
            }
            let dark = mode == "system" ? Theme.isDark(NSApp.effectiveAppearance) : mode == "dark"
            XCTAssertEqual(Theme.isDark(controller.container.effectiveAppearance), dark)
            try await Task.sleep(nanoseconds: 100_000_000)
            try assertRGB(terminal.nativeBackgroundColor, dark ? 0x1F1E1D : 0xFBFAF6)
            try assertRGB(terminal.nativeForegroundColor, dark ? 0xF5F4EF : 0x1F1E1D)
            try assertRGB(terminal.caretColor, 0xD77757)
            try assertRGB(terminal.selectedTextBackgroundColor, dark ? 0x264F78 : 0xD7E3F4)
            XCTAssertEqual(terminal.process.shellPid, pid)
            XCTAssertTrue(terminal.process.running)
        }
        XCTAssertNil(controller.container.appearance) // Still inherits the app/window.
    }
}
#endif
