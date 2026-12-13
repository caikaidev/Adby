#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// A single native text view is much cheaper than rebuilding hundreds of
/// independent SwiftUI Text views for every Logcat refresh. It remains selectable,
/// but never grabs first responder when the stream updates (so search keeps focus).
struct LogcatOutputView: NSViewRepresentable {
    let entries: [LogcatEntry]
    let follow: Bool
    var highlight: LogcatQuery = .empty

    final class Coordinator {
        var firstID: UUID?
        var lastID: UUID?
        var count = -1
        var highlightSource = ""
        var previouslyFollowing = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFontPanel = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = Theme.NS.text
        textView.backgroundColor = Theme.NS.surface
        textView.selectedTextAttributes = [.backgroundColor: Theme.NS.selection]
        scrollView.backgroundColor = Theme.NS.surface
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let firstID = entries.first?.id
        let lastID = entries.last?.id
        let changed = context.coordinator.firstID != firstID ||
            context.coordinator.lastID != lastID ||
            context.coordinator.count != entries.count ||
            context.coordinator.highlightSource != highlight.source
        if !changed {
            if follow && !context.coordinator.previouslyFollowing {
                textView.scrollToEndOfDocument(nil)
            }
            context.coordinator.previouslyFollowing = follow
            return
        }
        context.coordinator.firstID = firstID
        context.coordinator.lastID = lastID
        context.coordinator.count = entries.count
        context.coordinator.highlightSource = highlight.source
        context.coordinator.previouslyFollowing = follow

        let position = scrollView.contentView.bounds.origin
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let boldFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        let output = NSMutableAttributedString(string: "")
        for entry in entries {
            let color: NSColor
            switch entry.level {
            case "V": color = Theme.NS.logVerbose
            case "D": color = Theme.NS.logDebug
            case "I": color = Theme.NS.logInfo
            case "W": color = Theme.NS.logWarn
            case "E": color = Theme.NS.logError
            case "F": color = Theme.NS.logFatal
            default: color = Theme.NS.text
            }
            let offset = output.length
            output.append(NSAttributedString(string: entry.raw + "\n", attributes: [
                .font: entry.level == "F" || entry.level == "E" ? boldFont : font,
                .foregroundColor: color
            ]))
            if !highlight.isEmpty {
                for range in highlight.highlightRanges(in: entry) {
                    output.addAttribute(.backgroundColor, value: Theme.NS.logMatch,
                                        range: NSRange(location: offset + range.location, length: range.length))
                }
            }
        }
        textView.textStorage?.setAttributedString(output)
        if follow {
            textView.scrollToEndOfDocument(nil)
        } else {
            scrollView.contentView.scroll(to: position)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }
}
#endif
