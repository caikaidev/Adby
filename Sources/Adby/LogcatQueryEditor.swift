#if os(macOS)
import AppKit
import AdbyCore
import SwiftUI

/// What a key press should do while AppKit's suggestion list is visible.
enum LogcatCompletionKeyAction: Equatable {
    /// Deliver the key to AppKit (navigation, acceptance, shortcuts).
    case passThrough
    /// Close the list, then delete one character instead of letting AppKit
    /// treat the press only as "cancel completion".
    case dismissAndDelete
    /// Close the list before the key performs its normal edit.
    case dismissAndPassThrough(suppressAutomaticCompletion: Bool)

    /// AppKit hands the first delete press to the completion controller, which
    /// reverts the preview instead of deleting. Delete keys therefore have to
    /// be handled by the editor itself.
    static func action(keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                       hasActiveCompletion: Bool) -> LogcatCompletionKeyAction {
        guard hasActiveCompletion else { return .passThrough }
        if modifiers.contains(.command) || modifiers.contains(.control) {
            return .passThrough
        }
        switch keyCode {
        case 51, 117: // Delete (backspace), forward delete; ⌥ deletes a word
            return .dismissAndDelete
        case 53: // Escape
            return .dismissAndPassThrough(suppressAutomaticCompletion: false)
        case 48, 36, 76, 123, 124, 125, 126: // Tab, Return, keypad Enter, arrows
            return .passThrough
        default:
            // A typed character dismisses the list; do not immediately reopen it.
            return .dismissAndPassThrough(suppressAutomaticCompletion: true)
        }
    }
}

/// Native Logcat query field. AppKit's field editor supplies the completion
/// window, keyboard navigation and stable first-responder behavior.
struct LogcatQueryEditor: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    /// Builds full candidate tokens (including the field prefix) on demand, so
    /// suggestions reflect the current window without running on every redraw.
    var suggestionProvider: (LogcatCompletionToken) -> [String]
    var onSubmit: () -> Void
    var focusRequest = 0

    class CompletionTextView: NSTextView {
        private(set) var isApplyingCompletion = false
        private(set) var hasActiveCompletion = false
        /// Set when the completion was dismissed by the user, so the edit that
        /// dismissed it does not immediately reopen the list.
        private(set) var suppressNextAutomaticCompletion = false
        var onCompletionInsertion: () -> Void = {}

        override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange,
                                       movement: Int, isFinal flag: Bool) {
            // AppKit consumes completion keys before the field's command delegate.
            // Preview, acceptance and cancellation must not schedule another popup.
            onCompletionInsertion()
            hasActiveCompletion = !flag
            if flag { suppressNextAutomaticCompletion = false }
            isApplyingCompletion = true
            defer { isApplyingCompletion = false }
            super.insertCompletion(word, forPartialWordRange: charRange, movement: movement, isFinal: flag)
        }

        /// Clears the completion bookkeeping without touching the text.
        func dismissCompletionState() {
            hasActiveCompletion = false
        }

        /// Called before the editor deletes text while a suggestion is visible:
        /// drop any preview selection so one press removes exactly one character,
        /// and keep the list from reopening for this edit.
        func prepareForDeletionWhileCompleting() {
            hasActiveCompletion = false
            suppressNextAutomaticCompletion = true
            let selection = selectedRange()
            if selection.length > 0 {
                setSelectedRange(NSRange(location: NSMaxRange(selection), length: 0))
            }
        }

        /// Returns true once, when the dismissal edit must not reopen the list.
        func consumeSuppressedAutomaticCompletion() -> Bool {
            guard suppressNextAutomaticCompletion else { return false }
            suppressNextAutomaticCompletion = false
            return true
        }

        /// Keeps the suggestion list closed for the edit that dismissed it.
        func suppressAutomaticCompletionOnce() {
            suppressNextAutomaticCompletion = true
        }

        override func deleteBackward(_ sender: Any?) {
            if hasActiveCompletion { prepareForDeletionWhileCompleting() }
            super.deleteBackward(sender)
        }

        override func deleteForward(_ sender: Any?) {
            if hasActiveCompletion { prepareForDeletionWhileCompleting() }
            super.deleteForward(sender)
        }
    }

    final class CompletionCell: NSTextFieldCell {
        let editor = CompletionTextView()

        override func fieldEditor(for controlView: NSView) -> NSTextView? {
            editor.isFieldEditor = true
            return editor
        }
    }

    /// Installs a window-scoped key monitor so delete reaches the editor even
    /// while AppKit's suggestion list is up.
    final class QueryTextField: NSTextField {
        var onKeyDown: ((NSEvent, CompletionTextView) -> Bool)?
        private var keyMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            guard window != nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let editor = self.completionEditor(for: event),
                      self.onKeyDown?(event, editor) == true else { return event }
                return nil
            }
        }

        deinit {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        }

        private func completionEditor(for event: NSEvent) -> CompletionTextView? {
            guard let editor = currentEditor() as? CompletionTextView else { return nil }
            let ownsEvent = event.window === window || event.window?.parent === window
            guard ownsEvent, window?.firstResponder === editor else { return nil }
            return editor
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LogcatQueryEditor
        weak var field: NSTextField?
        weak var editor: CompletionTextView?
        private var completionGeneration: UInt = 0
        private var lastFocusRequest = 0

        init(parent: LogcatQueryEditor) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
            guard let editor = (field.currentEditor() as? CompletionTextView) ?? editorContext(for: field),
                  !editor.isApplyingCompletion, !editor.hasActiveCompletion else { return }
            if editor.consumeSuppressedAutomaticCompletion() { return }
            scheduleCompletion()
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            cancelAutomaticCompletion()
            if let field = notification.object as? NSTextField {
                editorContext(for: field)?.dismissCompletionState()
            }
        }

        func cancelAutomaticCompletion() {
            completionGeneration &+= 1
        }

        func updateFocusRequest(_ request: Int, for field: NSTextField) {
            guard request != lastFocusRequest else { return }
            lastFocusRequest = request
            cancelAutomaticCompletion()
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, self.lastFocusRequest == request,
                      let field, field.window != nil else { return }
                field.selectText(nil)
            }
        }

        func control(_ control: NSControl, textView: NSTextView,
                     completions words: [String], forPartialWordRange charRange: NSRange,
                     indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String] {
            let source = textView.string as NSString
            let before = source.substring(to: min(charRange.location, source.length))
            let partial = charRange.location + charRange.length <= source.length
                ? source.substring(with: charRange) : ""
            let token = LogcatCompletion.token(in: before + partial)
            let candidates = parent.suggestionProvider(token)
            let stripped = candidates.map { candidate -> String in
                if !before.isEmpty, candidate.hasPrefix(before) {
                    return String(candidate.dropFirst(before.count))
                }
                if !token.prefix.isEmpty, candidate.hasPrefix(token.prefix) {
                    return String(candidate.dropFirst(token.prefix.count))
                }
                return candidate
            }
            index.pointee = 0
            return stripped
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if let editor = textView as? CompletionTextView, editor.hasActiveCompletion {
                if selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.insertTab(_:)) {
                    return false // AppKit accepts the visible completion without submitting history.
                }
                if selector == #selector(NSResponder.deleteBackward(_:)) || selector == #selector(NSResponder.deleteForward(_:)) {
                    // The editor performs the delete; AppKit must not treat the
                    // press as a cancel-only completion step.
                    editor.prepareForDeletionWhileCompleting()
                    return false
                }
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if selector == #selector(NSTextView.complete(_:)) {
                cancelAutomaticCompletion()
                (textView as? CompletionTextView)?.dismissCompletionState()
                textView.complete(nil)
                return true
            }
            return false
        }

        /// Handles a delete/escape/character press while the suggestion list is up.
        /// Returns true when the event was consumed.
        func handleKeyDown(_ event: NSEvent, editor: CompletionTextView) -> Bool {
            // Never intercept keys an input method still owns.
            guard !editor.hasMarkedText() else { return false }
            let action = LogcatCompletionKeyAction.action(keyCode: event.keyCode,
                                                          modifiers: event.modifierFlags,
                                                          hasActiveCompletion: editor.hasActiveCompletion)
            switch action {
            case .passThrough:
                return false
            case .dismissAndDelete:
                editor.prepareForDeletionWhileCompleting()
                let deletesWholeWord = event.modifierFlags.contains(.option)
                switch (event.keyCode, deletesWholeWord) {
                case (117, true): editor.deleteWordForward(nil)
                case (117, false): editor.deleteForward(nil)
                case (_, true): editor.deleteWordBackward(nil)
                default: editor.deleteBackward(nil)
                }
                return true
            case .dismissAndPassThrough(let suppress):
                editor.dismissCompletionState()
                if suppress { editor.suppressAutomaticCompletionOnce() }
                return false
            }
        }

        private func editorContext(for field: NSTextField) -> CompletionTextView? {
            if let editor { return editor }
            return (field.cell as? CompletionCell)?.editor
        }

        private func scheduleCompletion() {
            guard let field else { return }
            cancelAutomaticCompletion()
            let generation = completionGeneration
            let value = field.stringValue
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.completionGeneration == generation, field.stringValue == value,
                      let editor = (field.currentEditor() as? CompletionTextView) ?? self.editorContext(for: field),
                      field.window?.firstResponder === editor,
                      !editor.isApplyingCompletion, !editor.hasActiveCompletion,
                      !editor.consumeSuppressedAutomaticCompletion() else { return }
                let location = editor.selectedRange().location
                let text = editor.string as NSString
                guard location <= text.length else { return }
                let prefix = text.substring(to: location)
                guard prefix.last?.isWhitespace == false,
                      let token = prefix.split(whereSeparator: { $0.isWhitespace }).last, !token.isEmpty else { return }
                editor.complete(nil)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = QueryTextField(string: text)
        let cell = CompletionCell(textCell: text)
        field.cell = cell
        field.isEditable = true
        field.isSelectable = true
        cell.usesSingleLineMode = true
        cell.editor.onCompletionInsertion = { [weak coordinator = context.coordinator] in
            coordinator?.cancelAutomaticCompletion()
        }
        field.delegate = context.coordinator
        field.placeholderString = placeholder
        field.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        field.focusRingType = .exterior
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.lineBreakMode = .byTruncatingTail
        field.cell?.sendsActionOnEndEditing = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.onKeyDown = { [weak coordinator = context.coordinator] event, editor in
            coordinator?.handleKeyDown(event, editor: editor) ?? false
        }
        context.coordinator.field = field
        context.coordinator.editor = cell.editor
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        if field.stringValue != text {
            let selection = field.currentEditor()?.selectedRange
            field.stringValue = text
            if let selection { (field.currentEditor() as? NSTextView)?.setSelectedRange(selection) }
        }
        context.coordinator.updateFocusRequest(focusRequest, for: field)
    }
}
#endif
