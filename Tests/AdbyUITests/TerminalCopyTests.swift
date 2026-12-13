#if os(macOS)
import AppKit
import SwiftUI
import SwiftTerm
import XCTest
@testable import Adby

@MainActor
final class TerminalCopyTests: XCTestCase {
    private final class KeyboardWindow: NSWindow {
        var simulatedKeyWindow = true
        override var isKeyWindow: Bool { simulatedKeyWindow }
    }

    func testCommandCCopiesSelectedBranchThroughSwiftUIHost() throws {
        _ = NSApplication.shared
        let controller = EmbeddedTerminalController()
        let window = KeyboardWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 300),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: EmbeddedTerminalView(controller: controller))
        window.contentView?.layoutSubtreeIfNeeded()
        let terminal = LocalProcessTerminalView(frame: controller.container.terminalFrame)
        controller.container.addSubview(terminal)
        window.makeFirstResponder(terminal)
        terminal.feed(text: "\u{1b}[35mfeature/copy-branch\u{1b}[0m")
        terminal.selectAll()
        let selection = try XCTUnwrap(terminal.getSelection())
        XCTAssertEqual(selection.trimmingCharacters(in: .whitespacesAndNewlines), "feature/copy-branch")

        let pasteboard = NSPasteboard.general
        let savedItems: [NSPasteboardItem] = pasteboard.pasteboardItems?.map { item in
            let saved = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { saved.setData(data, forType: type) }
            }
            return saved
        } ?? []
        defer {
            pasteboard.clearContents()
            if !savedItems.isEmpty { pasteboard.writeObjects(savedItems) }
        }
        // The backend's copy action works; the host must route Command-C to it.
        terminal.copy(self)
        XCTAssertEqual(pasteboard.string(forType: .string), selection)
        pasteboard.clearContents()
        pasteboard.setString("unchanged", forType: .string)
        func event(_ modifiers: NSEvent.ModifierFlags = .command) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                            characters: "c", charactersIgnoringModifiers: "c",
                            isARepeat: false, keyCode: 8)!
        }

        // Never intercept Control-C (interrupt) or shortcuts belonging to another field/window.
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event(.control)))
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event([.command, .shift])))
        window.simulatedKeyWindow = false
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event()))
        window.simulatedKeyWindow = true
        window.makeFirstResponder(nil)
        XCTAssertFalse(controller.container.performKeyEquivalent(with: event()))
        XCTAssertEqual(pasteboard.string(forType: .string), "unchanged")
        window.makeFirstResponder(terminal)

        XCTAssertTrue(window.performKeyEquivalent(with: event()))
        XCTAssertEqual(pasteboard.string(forType: .string), selection)
        XCTAssertEqual(terminal.getSelection(), selection)
        terminal.selectNone()
        XCTAssertTrue(window.performKeyEquivalent(with: event()))
        XCTAssertEqual(pasteboard.string(forType: .string), selection)

        // Agent TUIs can enable the enhanced keyboard protocol. Copy still belongs to the host.
        terminal.feed(text: "\u{1b}[>1u")
        terminal.selectAll()
        terminal.shouldSendCommandKeyToTerminal = { _ in true }
        pasteboard.clearContents()
        XCTAssertTrue(window.performKeyEquivalent(with: event()))
        XCTAssertEqual(pasteboard.string(forType: .string), terminal.getSelection())
    }
}
#endif
