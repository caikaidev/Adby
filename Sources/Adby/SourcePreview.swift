#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

enum SourceHighlight {
    static let maximumBytes = 256 * 1_024
    struct Token { let range: NSRange; let kind: Int }
    /// Line-bounded lexical highlighting, not a compiler or symbol resolver.
    static func tokens(_ text: String, extension ext: String, cancellation: CommandCancellation) throws -> [Token] {
        try ProjectSources.check(cancellation)
        guard ["xml", "kt", "java"].contains(ext), text.utf8.count <= maximumBytes else { return [] }
        let pattern = ext == "xml" ?
            #"<!--.*?-->|</?[\w:.-]+|[\w:.-]+(?=\s*=)|"[^"]*"|'[^']*'"# :
            #"//.*|/\*.*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\b(?:class|object|fun|val|var|if|else|return|private|public|protected|import|package|override|void|new|static|final|interface|true|false|null)\b|@\w+"#
        let regex = try NSRegularExpression(pattern: pattern)
        var result: [Token] = []
        var offset = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            try ProjectSources.check(cancellation)
            let string = String(line), length = line.utf16.count
            // Huge generated lines remain plain text.
            if length <= 8_192 {
                for match in regex.matches(in: string, range: NSRange(location: 0, length: length)) {
                    let token = (string as NSString).substring(with: match.range)
                    let kind = token.hasPrefix("//") || token.hasPrefix("/*") || token.hasPrefix("<!--") ? 0 :
                        (token.hasPrefix("\"") || token.hasPrefix("'") ? 1 : 2)
                    result.append(Token(range: NSRange(location: offset + match.range.location, length: match.range.length), kind: kind))
                }
            }
            offset += length + 1
        }
        return result
    }
    static func lineRange(_ text: String, line: Int) -> NSRange {
        let ns = text as NSString
        var offset = 0
        for _ in 1..<max(1, line) {
            guard offset < ns.length else { break }
            offset = NSMaxRange(ns.lineRange(for: NSRange(location: offset, length: 0)))
        }
        if offset >= ns.length { return NSRange(location: ns.length, length: 0) }
        return ns.lineRange(for: NSRange(location: offset, length: 0))
    }
    /// Literal, case-insensitive ranges of the active query. Capped so a
    /// one-character query cannot mark the entire file or stall typing.
    static func queryRanges(_ text: String, query: String, limit: Int = 2_000) -> [NSRange] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, text.utf8.count <= maximumBytes else { return [] }
        let ns = text as NSString
        var ranges: [NSRange] = []
        var offset = 0
        while ranges.count < limit, offset < ns.length {
            let found = ns.range(of: needle, options: [.caseInsensitive],
                                 range: NSRange(location: offset, length: ns.length - offset))
            guard found.location != NSNotFound, found.length > 0 else { break }
            ranges.append(found)
            offset = NSMaxRange(found)
        }
        return ranges
    }
}

struct SourceTextView: NSViewRepresentable {
    let text: String
    let tokens: [SourceHighlight.Token]
    let line: Int
    let revision: UUID
    var query: String = ""
    var onReady: (NSTextView) -> Void = { _ in }
    class Coordinator { var revision: UUID?; var query: String? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        let view = NSTextView(frame: scroll.contentView.bounds)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.layoutManager?.allowsNonContiguousLayout = true
        scroll.documentView = view
        scroll.verticalRulerView = SourceLineRuler(textView: view, scroll: scroll)
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        onReady(view)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let revisionChanged = context.coordinator.revision != revision
        let queryChanged = context.coordinator.query != query
        guard revisionChanged || queryChanged else { return }
        context.coordinator.revision = revision
        context.coordinator.query = query
        if revisionChanged {
            let value = NSMutableAttributedString(string: text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.textColor])
            for token in tokens {
                value.addAttribute(.foregroundColor, value: [NSColor.secondaryLabelColor, .systemGreen, .systemPurple][token.kind], range: token.range)
            }
            addHighlights(to: value, query: query)
            view.textStorage?.setAttributedString(value)
            let range = SourceHighlight.lineRange(text, line: line)
            view.setSelectedRange(range)
            view.scrollRangeToVisible(range)
            (scroll.verticalRulerView as? SourceLineRuler)?.updateLines(text)
        } else if let storage = view.textStorage {
            addHighlights(to: storage, query: query)
        }
    }
    private func addHighlights(to value: NSMutableAttributedString, query: String) {
        value.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: value.length))
        for range in SourceHighlight.queryRanges(text, query: query) {
            value.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.32), range: range)
        }
    }
}

final class SourceLineRuler: NSRulerView {
    weak var textView: NSTextView?
    private var starts = [0]
    init(textView: NSTextView, scroll: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scroll, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 58
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func updateLines(_ text: String) {
        starts = [0]
        for (offset, unit) in text.utf16.enumerated() where unit == 10 { starts.append(offset + 1) }
        needsDisplay = true
    }
    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let view = textView, let layout = view.layoutManager, let container = view.textContainer else { return }
        let visible = layout.glyphRange(forBoundingRect: view.visibleRect, in: container)
        let characters = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        for (index, start) in starts.enumerated() {
            if start < characters.location && index + 1 < starts.count && starts[index + 1] <= characters.location { continue }
            if start > NSMaxRange(characters) { break }
            guard start < (view.string as NSString).length else { continue }
            let glyph = layout.glyphIndexForCharacter(at: start)
            let box = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let point = convert(NSPoint(x: 0, y: box.minY + view.textContainerOrigin.y), from: view)
            ("\(index + 1)" as NSString).draw(at: NSPoint(x: 6, y: point.y), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
        }
    }
}
#endif
