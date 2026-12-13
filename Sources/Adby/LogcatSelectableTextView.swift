#if os(macOS)
import AppKit
import AdbyCore

struct LogcatTextSelection: Equatable {
    let entryID: UUID
    let field: LogcatRuleCondition.Field
    let range: NSRange

    func text(in entries: [LogcatEntry]) -> String? {
        guard let entry = entries.first(where: { $0.id == entryID }) else { return nil }
        let value = field == .tag ? entry.tag ?? "" : entry.message
        guard range.location != NSNotFound, range.location >= 0, range.length > 0,
              range.location <= (value as NSString).length,
              range.length <= (value as NSString).length - range.location else { return nil }
        return (value as NSString).substring(with: range)
    }
}

/// Each visible cell owns its text system; no shared field editor can carry a
/// selection into a reused cell. The coordinator owns the durable ID/range.
final class LogcatSelectableTextView: NSTextView, NSTextViewDelegate {
    private let backingStorage: NSTextStorage?
    var entryID: UUID?
    var field: LogcatRuleCondition.Field = .message
    var configuring = false
    var onSelection: (LogcatSelectableTextView) -> Void = { _ in }
    var onBeginSelection: (NSEvent) -> Void = { _ in }
    var onEndSelection: () -> Void = {}
    var onRowMouseDown: (NSEvent) -> Void = { _ in }
    var menuBuilder: (NSEvent) -> NSMenu? = { _ in nil }
    var copySelection: () -> Void = {}

    override init(frame: NSRect, textContainer: NSTextContainer? = nil) {
        let container: NSTextContainer
        if let textContainer {
            container = textContainer
            backingStorage = textContainer.layoutManager?.textStorage
        } else {
            let storage = NSTextStorage()
            backingStorage = storage
            let layout = NSLayoutManager()
            container = NSTextContainer(size: NSSize(width: frame.width, height: .greatestFiniteMagnitude))
            storage.addLayoutManager(layout)
            layout.addTextContainer(container)
        }
        super.init(frame: frame, textContainer: container)
        isEditable = false
        isSelectable = true
        isRichText = false
        drawsBackground = false
        textContainerInset = NSSize(width: 0, height: 4)
        self.textContainer?.lineFragmentPadding = 2
        isVerticallyResizable = false
        isHorizontallyResizable = false
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func textViewDidChangeSelection(_ notification: Notification) {
        if !configuring { onSelection(self) }
    }

    override func mouseDown(with event: NSEvent) {
        if !event.modifierFlags.intersection([.command, .shift]).isEmpty {
            onRowMouseDown(event)
            return
        }
        onBeginSelection(event)
        defer { onEndSelection() }
        super.mouseDown(with: event)
        onSelection(self)
    }

    // NSTextView's default right click may select the word under the pointer.
    override func rightMouseDown(with event: NSEvent) {
        if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuBuilder(event) }
    override func copy(_ sender: Any?) { copySelection() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "c" {
            copySelection()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
#endif
