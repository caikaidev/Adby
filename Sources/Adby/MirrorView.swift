#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Live mirror surface. Mouse becomes a single touch pointer, the wheel becomes
/// scroll events, keys become Android key codes and typed text (including IME
/// composition) is injected as text. Command shortcuts are left to the app.
struct MirrorView: NSViewRepresentable {
    @ObservedObject var session: MirrorSession
    /// Off while the inspector covers the mirror, so typing never reaches the device unseen.
    var interactive = true

    func makeNSView(context: Context) -> MirrorInputView {
        let view = MirrorInputView()
        view.session = session
        return view
    }

    func updateNSView(_ view: MirrorInputView, context: Context) {
        view.session = session
        view.interactive = interactive
        view.needsLayout = true
    }
}

final class MirrorInputView: NSView, NSTextInputClient {
    weak var session: MirrorSession? {
        didSet {
            guard session !== oldValue else { return }
            oldValue?.displayLayer.removeFromSuperlayer()
            if let layer = session?.displayLayer { self.layer?.addSublayer(layer) }
            needsLayout = true
        }
    }
    var interactive = true {
        didSet {
            guard !interactive, let window, window.firstResponder === self else { return }
            window.makeFirstResponder(nil)
        }
    }
    private var touching = false
    private var markedText = NSAttributedString()
    private var scrollRemainder = CGPoint.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { interactive }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        guard let layer = session?.displayLayer else { return }
        if layer.superlayer !== self.layer { self.layer?.addSublayer(layer) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = bounds
        CATransaction.commit()
    }

    private var geometry: MirrorGeometry? {
        guard let session, session.videoSize.width > 0 else { return nil }
        return MirrorGeometry(viewSize: bounds.size, videoSize: session.videoSize)
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    // MARK: Pointer

    override func mouseDown(with event: NSEvent) {
        guard interactive else { return }
        window?.makeFirstResponder(self)
        guard let position = geometry?.position(forView: point(event)) else { return }
        touching = true
        session?.send(MirrorProtocol.injectTouch(action: .down, position: position, pressure: 1,
                                                 buttons: MirrorProtocol.primaryButton))
    }

    override func mouseDragged(with event: NSEvent) {
        guard touching, let position = geometry?.position(forView: point(event), clamped: true) else { return }
        session?.send(MirrorProtocol.injectTouch(action: .move, position: position, pressure: 1,
                                                 buttons: MirrorProtocol.primaryButton))
    }

    override func mouseUp(with event: NSEvent) {
        guard touching else { return }
        touching = false
        guard let position = geometry?.position(forView: point(event), clamped: true) else { return }
        session?.send(MirrorProtocol.injectTouch(action: .up, position: position, pressure: 0, buttons: 0))
    }

    /// Right click is Back (or wakes the screen), as in scrcpy.
    override func rightMouseDown(with event: NSEvent) {
        guard interactive else { return }
        window?.makeFirstResponder(self)
        session?.send(MirrorProtocol.backOrScreenOn(action: .down))
    }

    override func rightMouseUp(with event: NSEvent) {
        session?.send(MirrorProtocol.backOrScreenOn(action: .up))
    }

    override func scrollWheel(with event: NSEvent) {
        guard interactive, let position = geometry?.position(forView: point(event), clamped: true) else { return }
        // Trackpads report points; Android expects roughly one unit per wheel notch.
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 / 12 : 1
        var dx = -event.scrollingDeltaX * scale + scrollRemainder.x
        var dy = event.scrollingDeltaY * scale + scrollRemainder.y
        if event.hasPreciseScrollingDeltas {
            // Accumulate tiny trackpad deltas so slow scrolls still move the page.
            if abs(dx) < 0.05 && abs(dy) < 0.05 { scrollRemainder = CGPoint(x: dx, y: dy); return }
            scrollRemainder = .zero
        }
        dx = min(max(dx, -16), 16)
        dy = min(max(dy, -16), 16)
        guard dx != 0 || dy != 0 else { return }
        session?.send(MirrorProtocol.injectScroll(position: position, horizontal: Float(dx), vertical: Float(dy)))
    }

    // MARK: Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    override func keyDown(with event: NSEvent) {
        if !interactive || event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        if markedText.length == 0, let code = MirrorKeys.androidKeycode(for: event) {
            session?.send(MirrorProtocol.injectKeycode(action: .down, keycode: code, repeat: event.isARepeat ? 1 : 0,
                                                       metaState: MirrorKeys.metaState(event.modifierFlags)))
            return
        }
        interpretKeyEvents([event])
    }

    override func keyUp(with event: NSEvent) {
        if !interactive || event.modifierFlags.contains(.command) { super.keyUp(with: event); return }
        if markedText.length == 0, let code = MirrorKeys.androidKeycode(for: event) {
            session?.send(MirrorProtocol.injectKeycode(action: .up, keycode: code,
                                                       metaState: MirrorKeys.metaState(event.modifierFlags)))
        }
    }

    override func doCommand(by selector: Selector) {}

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        markedText = NSAttributedString()
        guard !text.isEmpty else { return }
        // Committed input-method text (e.g. Pinyin) can't be typed key by key; paste it instead.
        guard MirrorProtocol.canInjectAsText(text) else {
            session?.send(MirrorProtocol.setClipboard(text, paste: true))
            return
        }
        var rest = Substring(text)
        // Respect the 300-byte message limit without splitting characters.
        while !rest.isEmpty {
            var chunk = ""
            while let c = rest.first, chunk.utf8.count + String(c).utf8.count <= MirrorProtocol.injectTextMaxLength {
                chunk.append(c); rest = rest.dropFirst()
            }
            if chunk.isEmpty { rest = rest.dropFirst(); continue }
            session?.send(MirrorProtocol.injectText(chunk))
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? NSAttributedString) ?? NSAttributedString(string: string as? String ?? "")
    }

    func unmarkText() { markedText = NSAttributedString() }
    func selectedRange() -> NSRange { NSRange(location: markedText.length, length: 0) }
    func markedRange() -> NSRange { markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { markedText.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Candidate windows open near the bottom-left of the mirror.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        let local = NSRect(x: bounds.minX + 12, y: bounds.maxY - 40, width: 1, height: 20)
        return window.convertToScreen(convert(local, to: nil))
    }
}

/// macOS virtual key → Android `KEYCODE_*`. Plain printable keys are not
/// mapped: they go through the input method and arrive as text.
enum MirrorKeys {
    static let enter: UInt32 = 66
    private static let special: [UInt16: UInt32] = [
        36: 66, 76: 66,        // return, keypad enter → ENTER
        51: 67,                // delete → DEL
        117: 112,              // forward delete → FORWARD_DEL
        48: 61,                // tab → TAB
        53: 111,               // escape → ESCAPE
        123: 21, 124: 22, 125: 20, 126: 19, // arrows → DPAD
        115: 122, 119: 123,    // home, end → MOVE_HOME, MOVE_END
        116: 92, 121: 93,      // page up/down
    ]

    static func androidKeycode(for event: NSEvent) -> UInt32? {
        if let code = special[event.keyCode] { return code }
        // Control/Option shortcuts (e.g. ⌃A select all) go as key codes with meta state.
        guard !event.modifierFlags.intersection([.control, .option]).isEmpty,
              let base = event.charactersIgnoringModifiers?.lowercased().unicodeScalars.first else { return nil }
        switch base {
        case "a"..."z": return 29 + base.value - UnicodeScalar("a").value
        case "0"..."9": return 7 + base.value - UnicodeScalar("0").value
        case " ": return 62
        default: return nil
        }
    }

    static func metaState(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var meta: UInt32 = 0
        if flags.contains(.shift) { meta |= 0x1 | 0x40 }
        if flags.contains(.option) { meta |= 0x2 | 0x10 }
        if flags.contains(.control) { meta |= 0x1000 | 0x2000 }
        return meta
    }
}
#endif
