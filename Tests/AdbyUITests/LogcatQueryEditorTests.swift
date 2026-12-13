#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Adby
@testable import AdbyCore

@MainActor
final class LogcatQueryEditorTests: XCTestCase {
    private final class Editor: LogcatQueryEditor.CompletionTextView {
        var requests = 0
        var onChange: () -> Void = {}
        override func complete(_ sender: Any?) { requests += 1 }
        override func didChangeText() {
            super.didChangeText()
            onChange()
        }
    }

    private final class Field: NSTextField {
        weak var editingView: NSText?
        override func currentEditor() -> NSText? { editingView }
    }

    @MainActor private final class Harness {
        var text = ""
        var submissions = 0
        var requestedTokens: [LogcatCompletionToken] = []
        var provider: (LogcatCompletionToken) -> [String] = { _ in ["tag:tcplink", "tag:TcpLinkWrapper"] }
        let field = Field()
        let editor = Editor()
        let window: NSWindow
        var coordinator: LogcatQueryEditor.Coordinator!

        init() {
            _ = NSApplication.shared
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let provider: (LogcatCompletionToken) -> [String] = { [weak self] token in
                guard let self else { return [] }
                self.requestedTokens.append(token)
                return self.provider(token)
            }
            coordinator = LogcatQueryEditor.Coordinator(parent: LogcatQueryEditor(
                text: Binding(get: { [weak self] in self?.text ?? "" }, set: { [weak self] in self?.text = $0 }),
                placeholder: "", suggestionProvider: provider,
                onSubmit: { [weak self] in self?.submissions += 1 }))
            coordinator.field = field
            coordinator.editor = editor
            field.editingView = editor
            window.contentView?.addSubview(field)
            window.contentView?.addSubview(editor)
            XCTAssertTrue(window.makeFirstResponder(editor))
            editor.onCompletionInsertion = { [weak self] in self?.coordinator.cancelAutomaticCompletion() }
            editor.onChange = { [weak self] in
                guard let self else { return }
                self.field.stringValue = self.editor.string
                self.coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification,
                                                                   object: self.field))
            }
        }

        func edit(_ value: String) {
            editor.string = value
            editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
            editor.didChangeText()
        }

        func insert(_ word: String, final: Bool, movement: NSTextMovement) {
            editor.insertCompletion(word,
                                    forPartialWordRange: NSRange(location: 4, length: (editor.string as NSString).length - 4),
                                    movement: movement.rawValue, isFinal: final)
        }

        func keyEvent(keyCode: UInt16, characters: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                             timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters,
                             isARepeat: false, keyCode: keyCode)!
        }

        func deleteBackward() -> Bool {
            coordinator.handleKeyDown(keyEvent(keyCode: 51, characters: "\u{7F}"), editor: editor)
        }

        func escape() -> Bool {
            coordinator.handleKeyDown(keyEvent(keyCode: 53, characters: "\u{1B}"), editor: editor)
        }
    }

    private func drainCompletionQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testEnterAcceptsPreviewWithoutReopeningOrSubmitting() async {
        let harness = Harness()
        defer { harness.window.close() }
        harness.edit("tag:")
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 1)
        var index = 0
        _ = harness.coordinator.control(harness.field, textView: harness.editor, completions: [],
                                        forPartialWordRange: NSRange(location: 4, length: 0),
                                        indexOfSelectedItem: &index)
        XCTAssertEqual(harness.requestedTokens.last?.field, .tag)

        harness.insert("tcplink", final: false, movement: .down)
        XCTAssertTrue(harness.editor.hasActiveCompletion)
        XCTAssertFalse(harness.coordinator.control(harness.field, textView: harness.editor,
                                                   doCommandBy: #selector(NSResponder.insertNewline(_:))))
        // AppKit accepts directly, without invoking the control's command delegate.
        harness.insert("tcplink", final: true, movement: .return)
        await drainCompletionQueue()
        XCTAssertEqual(harness.text, "tag:tcplink")
        XCTAssertFalse(harness.editor.hasActiveCompletion)
        XCTAssertEqual(harness.editor.requests, 1)
        XCTAssertEqual(harness.submissions, 0)

        XCTAssertTrue(harness.coordinator.control(harness.field, textView: harness.editor,
                                                  doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(harness.submissions, 1)
        harness.edit("tag:TcpLinkW")
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 2)
    }

    func testFinalInsertionCancelsQueuedRequestEvenWhenTextIsUnchanged() async {
        for movement: NSTextMovement in [.return, .tab, .cancel] {
            let harness = Harness()
            harness.edit("tag:tcplink") // A queued automatic request still has the same text.
            harness.insert("tcplink", final: true, movement: movement)
            await drainCompletionQueue()
            XCTAssertEqual(harness.editor.requests, 0, "\(movement)")
            XCTAssertEqual(harness.text, "tag:tcplink")
            XCTAssertFalse(harness.editor.hasActiveCompletion)
            harness.window.close()
        }
    }

    func testExplicitCompletionStillWorksAfterAcceptance() async {
        let harness = Harness()
        defer { harness.window.close() }
        harness.edit("tag:tcp")
        harness.insert("tcplink", final: true, movement: .return)
        XCTAssertTrue(harness.coordinator.control(harness.field, textView: harness.editor,
                                                  doCommandBy: #selector(NSTextView.complete(_:))))
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 1)
        XCTAssertEqual(harness.submissions, 0)
    }

    func testDeleteWhileCompletingRemovesOneCharacterWithoutReopening() async {
        let harness = Harness()
        defer { harness.window.close() }
        harness.edit("tag:tcplink")
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 1)
        harness.insert("tcplink", final: false, movement: .down)
        XCTAssertTrue(harness.editor.hasActiveCompletion)

        XCTAssertTrue(harness.deleteBackward(), "The delete press is handled by the editor")
        XCTAssertEqual(harness.editor.string, "tag:tcplin")
        XCTAssertEqual(harness.text, "tag:tcplin")
        XCTAssertFalse(harness.editor.hasActiveCompletion)
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 1, "Dismissing with Delete must not reopen the list")

        harness.edit("tag:tcpli")
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 2, "Typing again resumes suggestions")
    }

    func testDeleteDoesNotConsumeTheKeyOnceTheListIsClosed() async {
        let harness = Harness()
        defer { harness.window.close() }
        harness.edit("tag:tcp")
        await drainCompletionQueue()
        harness.insert("tcplink", final: true, movement: .return)
        XCTAssertFalse(harness.deleteBackward(), "Normal editing keys pass through to AppKit")
        XCTAssertFalse(harness.editor.hasActiveCompletion)
    }

    func testCommandDelegateDeleteClearsStateAndLetsTheEditorDelete() {
        let harness = Harness()
        defer { harness.window.close() }
        harness.insert("tcplink", final: false, movement: .down)
        XCTAssertTrue(harness.editor.hasActiveCompletion)
        XCTAssertFalse(harness.coordinator.control(harness.field, textView: harness.editor,
                                                   doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        XCTAssertFalse(harness.editor.hasActiveCompletion)
        XCTAssertTrue(harness.editor.consumeSuppressedAutomaticCompletion())
    }

    func testEscapeDismissesCompletionStateAndKeepsText() async {
        let harness = Harness()
        defer { harness.window.close() }
        harness.edit("tag:tcp")
        await drainCompletionQueue()
        harness.insert("tcplink", final: false, movement: .down)
        XCTAssertTrue(harness.editor.hasActiveCompletion)

        XCTAssertFalse(harness.escape(), "Escape reaches AppKit so it can cancel the list")
        XCTAssertFalse(harness.editor.hasActiveCompletion)
        XCTAssertEqual(harness.editor.string, "tag:tcplink")
        harness.edit("tag:tcpl")
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 2, "A dismissed completion must not block future ones")
    }

    func testTypedCharacterDismissesStateWithoutReopeningImmediately() async {
        let harness = Harness()
        defer { harness.window.close() }
        harness.edit("tag:tcp")
        await drainCompletionQueue()
        harness.insert("tcplink", final: false, movement: .down)

        let typed = harness.keyEvent(keyCode: 0, characters: "x")
        XCTAssertFalse(harness.coordinator.handleKeyDown(typed, editor: harness.editor))
        XCTAssertFalse(harness.editor.hasActiveCompletion)
        harness.edit("tag:tcplinkx")
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 1, "The dismissing edit does not reopen the list")

        harness.edit("tag:tcplinkxy")
        await drainCompletionQueue()
        XCTAssertEqual(harness.editor.requests, 2)
    }

    func testKeyPolicyOnlyHijacksDeleteWhileCompleting() {
        func action(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = [], active: Bool = true) -> LogcatCompletionKeyAction {
            LogcatCompletionKeyAction.action(keyCode: keyCode, modifiers: flags, hasActiveCompletion: active)
        }
        XCTAssertEqual(action(51), .dismissAndDelete)
        XCTAssertEqual(action(117), .dismissAndDelete)
        XCTAssertEqual(action(53), .dismissAndPassThrough(suppressAutomaticCompletion: false))
        XCTAssertEqual(action(48), .passThrough)
        XCTAssertEqual(action(36), .passThrough)
        XCTAssertEqual(action(125), .passThrough)
        XCTAssertEqual(action(0), .dismissAndPassThrough(suppressAutomaticCompletion: true))
        XCTAssertEqual(action(51, .option), .dismissAndDelete, "⌥⌫ deletes a word too")
        XCTAssertEqual(action(51, .command), .passThrough, "⌘-shortcuts keep working")
        XCTAssertEqual(action(51, .control), .passThrough)
        XCTAssertEqual(action(51, active: false), .passThrough)
    }

    func testDelegateStripsTheFieldPrefixForThePartialWord() {
        let harness = Harness()
        defer { harness.window.close() }
        harness.provider = { token in
            token.field == .tag ? ["tag:NetworkClient", "tag:Netmap"] : []
        }
        harness.editor.string = "tag:Net"
        var index = 0
        let words = harness.coordinator.control(harness.field, textView: harness.editor, completions: [],
                                                forPartialWordRange: NSRange(location: 4, length: 3),
                                                indexOfSelectedItem: &index)
        XCTAssertEqual(words, ["NetworkClient", "Netmap"])
        XCTAssertEqual(harness.requestedTokens.last?.value, "Net")
        XCTAssertEqual(index, 0)
    }

    func testCellProvidesDedicatedNativeFieldEditor() {
        let cell = LogcatQueryEditor.CompletionCell(textCell: "")
        let field = NSTextField()
        XCTAssertTrue(cell.fieldEditor(for: field) === cell.editor)
        XCTAssertTrue(cell.editor.isFieldEditor)
    }

    func testFocusRequestSelectsQueryOnlyWhenRequested() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = NSTextField(string: "tag:网络")
        field.cell = LogcatQueryEditor.CompletionCell(textCell: field.stringValue)
        field.isEditable = true
        field.isSelectable = true
        field.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
        window.contentView?.addSubview(field)
        let coordinator = LogcatQueryEditor.Coordinator(parent: LogcatQueryEditor(
            text: .constant(field.stringValue), placeholder: "", suggestionProvider: { _ in [] }, onSubmit: {}))
        coordinator.updateFocusRequest(1, for: field)
        await drainCompletionQueue()
        let editor = try XCTUnwrap(field.currentEditor())
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: (field.stringValue as NSString).length))

        editor.selectedRange = NSRange(location: 2, length: 0)
        coordinator.updateFocusRequest(1, for: field) // A log refresh must not steal the selection.
        await drainCompletionQueue()
        XCTAssertEqual(editor.selectedRange, NSRange(location: 2, length: 0))
        coordinator.updateFocusRequest(2, for: field)
        await drainCompletionQueue()
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: (field.stringValue as NSString).length))
    }
}
#endif
