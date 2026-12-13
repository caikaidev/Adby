import Foundation

/// Phase-2 chat Markdown tuned for streaming agent output: headings (ATX and
/// setext), nested lists, task lists, tables, quotes, code and the common inline
/// spans. Not full CommonMark (no reference links, HTML, math), but unknown
/// syntax is emitted literally instead of being dropped.
public struct MarkdownLite: Sendable, Equatable {
    public enum Inline: Sendable, Equatable {
        case text(String)
        case bold(String)
        case italic(String)
        case code(String)
        case link(text: String, url: String)
        case strikethrough(String)
        // Nested spans keep their children's formatting, e.g. **see `file.kt`**.
        case boldInlines([Inline])
        case italicInlines([Inline])
        case strikeInlines([Inline])
        case image(alt: String, url: String)
    }

    public enum TableAlignment: Sendable, Equatable {
        case leading, center, trailing
    }

    public enum Block: Sendable, Equatable {
        case paragraph([Inline])
        case heading(level: Int, [Inline])
        case bullet(depth: Int, [Inline])
        case numbered(depth: Int, number: Int, [Inline])
        case task(checked: Bool, depth: Int, [Inline])
        case quote([Inline])
        case code(language: String?, text: String, isComplete: Bool)
        case table(header: [[Inline]], rows: [[[Inline]]], alignments: [TableAlignment])
        case divider
    }

    // MARK: - Block parsing

    public static func parse(_ markdown: String) -> [Block] {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var blocks: [Block] = []
        var paragraph: [String] = []
        var lastLineWasQuote = false
        var index = 0

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(inlines(paragraph.joined(separator: "\n"))))
            paragraph.removeAll()
        }

        while index < lines.count {
            let line = String(lines[index])
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                lastLineWasQuote = false
                let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                var closed = false
                index += 1
                while index < lines.count {
                    let candidate = String(lines[index])
                    if candidate.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        closed = true
                        index += 1
                        break
                    }
                    code.append(candidate)
                    index += 1
                }
                blocks.append(.code(
                    language: language.isEmpty ? nil : language,
                    text: code.joined(separator: "\n"),
                    isComplete: closed
                ))
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                lastLineWasQuote = false
                index += 1
                continue
            }

            // Tables: header row + `| --- |` alignment row.
            if let table = parseTable(lines: lines, from: index) {
                flushParagraph()
                blocks.append(table.block)
                lastLineWasQuote = false
                index = table.next
                continue
            }

            // Setext headings: `Title` followed by `===` / `---`.
            if let level = setextLevel(trimmed), !paragraph.isEmpty {
                let title = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                paragraph.removeAll()
                blocks.append(.heading(level: level, inlines(title)))
                lastLineWasQuote = false
                index += 1
                continue
            }

            if isDivider(trimmed) {
                flushParagraph()
                lastLineWasQuote = false
                blocks.append(.divider)
                index += 1
                continue
            }

            if let heading = heading(line) {
                flushParagraph()
                lastLineWasQuote = false
                blocks.append(.heading(level: heading.level, inlines(heading.text)))
                index += 1
                continue
            }

            if let quote = quote(line) {
                flushParagraph()
                let inlines = self.inlines(quote)
                if lastLineWasQuote, case .quote(let existing)? = blocks.last {
                    blocks[blocks.count - 1] = .quote(coalesce(existing + [.text("\n")] + inlines))
                } else {
                    blocks.append(.quote(inlines))
                }
                lastLineWasQuote = true
                index += 1
                continue
            }
            lastLineWasQuote = false

            if let bullet = bullet(line) {
                flushParagraph()
                if let task = taskItem(bullet.text) {
                    blocks.append(.task(checked: task.checked, depth: bullet.depth, inlines(task.text)))
                } else {
                    blocks.append(.bullet(depth: bullet.depth, inlines(bullet.text)))
                }
                index += 1
                continue
            }

            if let numbered = numbered(line) {
                flushParagraph()
                blocks.append(.numbered(depth: numbered.depth, number: numbered.number, inlines(numbered.text)))
                index += 1
                continue
            }

            paragraph.append(trimmed)
            index += 1
        }

        flushParagraph()
        return blocks
    }

    /// Small LRU memo: the transcript parses the same growing string on every
    /// frame, and only the tail changes between chunks. Several entries are
    /// kept because the streaming view parses stable and tail parts of the
    /// same message alternately.
    public static func parseCached(_ markdown: String) -> [Block] {
        cacheLock.lock()
        if let index = cachedOrder.firstIndex(of: markdown), let blocks = cachedBlocks[markdown] {
            cachedOrder.remove(at: index)
            cachedOrder.insert(markdown, at: 0)
            cacheLock.unlock()
            return blocks
        }
        cacheLock.unlock()

        let blocks = parse(markdown)
        cacheLock.lock()
        cachedOrder.insert(markdown, at: 0)
        cachedBlocks[markdown] = blocks
        if cachedOrder.count > cacheCapacity {
            let evicted = cachedOrder.removeLast()
            cachedBlocks.removeValue(forKey: evicted)
        }
        cacheLock.unlock()
        return blocks
    }

    private static let cacheCapacity = 8
    private static let cacheLock = NSLock()
    private static var cachedOrder: [String] = []
    private static var cachedBlocks: [String: [Block]] = [:]

    private static func isDivider(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        guard let first = trimmed.first, "-*_".contains(first) else { return false }
        return trimmed.allSatisfy { $0 == first }
    }

    private static func setextLevel(_ trimmed: String) -> Int? {
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy({ $0 == "=" }) { return 1 }
        if trimmed.count >= 2, trimmed.allSatisfy({ $0 == "-" }) { return 2 }
        return nil
    }

    private static func indentation(_ line: String) -> Int {
        var count = 0
        for character in line {
            if character == " " {
                count += 1
            } else if character == "\t" {
                count += 2
            } else {
                break
            }
        }
        return count
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let level = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func quote(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.first == ">" else { return nil }
        return String(trimmed.dropFirst().drop(while: { $0 == " " || $0 == "\t" }))
    }

    private static func bullet(_ line: String) -> (depth: Int, text: String)? {
        let indent = indentation(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, "-*+".contains(first) else { return nil }
        let rest = trimmed.dropFirst()
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let text = rest.drop(while: { $0 == " " || $0 == "\t" })
        guard !text.isEmpty else { return nil }
        return (min(indent / 2, 6), String(text))
    }

    private static func numbered(_ line: String) -> (depth: Int, number: Int, text: String)? {
        let indent = indentation(line)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var index = trimmed.startIndex
        var digits = ""
        while index < trimmed.endIndex, trimmed[index].isNumber {
            digits.append(trimmed[index])
            index = trimmed.index(after: index)
        }
        guard let number = Int(digits), index < trimmed.endIndex else { return nil }
        guard trimmed[index] == "." || trimmed[index] == ")" else { return nil }
        index = trimmed.index(after: index)
        guard index < trimmed.endIndex, trimmed[index] == " " || trimmed[index] == "\t" else { return nil }
        let text = trimmed[index...].trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (min(indent / 2, 6), number, text)
    }

    private static func taskItem(_ text: String) -> (checked: Bool, text: String)? {
        guard text.hasPrefix("["), text.count >= 4 else { return nil }
        let characters = Array(text.prefix(4))
        guard characters[1] == " " || characters[1] == "x" || characters[1] == "X",
              characters[2] == "]" else { return nil }
        var rest = text.dropFirst(3)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        rest = rest.drop(while: { $0 == " " || $0 == "\t" })
        guard !rest.isEmpty else { return nil }
        return (characters[1] != " ", String(rest))
    }

    // MARK: - Inline parsing

    public static func inlines(_ text: String) -> [Inline] {
        parseInlines(text, depth: 0)
    }

    private static func parseInlines(_ text: String, depth: Int) -> [Inline] {
        var result: [Inline] = []
        var plain = ""
        var index = text.startIndex

        func flushPlain() {
            guard !plain.isEmpty else { return }
            result.append(.text(plain))
            plain.removeAll()
        }

        while index < text.endIndex {
            let character = text[index]

            if character == "\\" {
                let after = text.index(after: index)
                if after < text.endIndex, "\\`*_{}[]()#+-.!~|>".contains(text[after]) {
                    plain.append(text[after])
                    index = text.index(after: after)
                    continue
                }
            }

            if character == "`" {
                let after = text.index(after: index)
                if let close = text[after...].firstIndex(of: "`"), close > after {
                    flushPlain()
                    result.append(.code(String(text[after..<close])))
                    index = text.index(after: close)
                    continue
                }
            }

            if character == "!", text[index...].hasPrefix("!["),
               let image = parseLink(text, at: text.index(after: index)) {
                flushPlain()
                result.append(.image(alt: image.text, url: image.url))
                index = image.end
                continue
            }

            if character == "[", let link = parseLink(text, at: index) {
                flushPlain()
                result.append(.link(text: link.text, url: link.url))
                index = link.end
                continue
            }

            if character == "<" {
                let after = text.index(after: index)
                if let close = text[after...].firstIndex(of: ">") {
                    let inner = String(text[after..<close])
                    if inner.hasPrefix("http://") || inner.hasPrefix("https://") || inner.hasPrefix("mailto:") {
                        flushPlain()
                        result.append(.link(text: inner, url: inner))
                        index = text.index(after: close)
                        continue
                    }
                }
            }

            if character == "*" || character == "_" || character == "~" {
                if let emphasis = parseEmphasis(text, at: index, depth: depth) {
                    flushPlain()
                    result.append(emphasis.inline)
                    index = emphasis.end
                    continue
                }
            }

            plain.append(character)
            index = text.index(after: index)
        }

        flushPlain()
        return coalesce(result)
    }

    private static func coalesce(_ inlines: [Inline]) -> [Inline] {
        var result: [Inline] = []
        for inline in inlines {
            if case .text(let value) = inline, case .text(let previous)? = result.last {
                result[result.count - 1] = .text(previous + value)
            } else {
                result.append(inline)
            }
        }
        return result
    }

    private static func parseLink(
        _ text: String,
        at index: String.Index
    ) -> (text: String, url: String, end: String.Index)? {
        // Streaming chunks can end mid-syntax, so `index` may already be past
        // the end (e.g. the final character was `!`).
        guard index < text.endIndex else { return nil }
        let labelStart = text.index(after: index)
        guard let labelEnd = text[labelStart...].firstIndex(of: "]") else { return nil }
        let parenthesis = text.index(after: labelEnd)
        guard parenthesis < text.endIndex, text[parenthesis] == "(" else { return nil }
        let urlStart = text.index(after: parenthesis)
        guard let urlEnd = text[urlStart...].firstIndex(of: ")") else { return nil }
        let label = String(text[labelStart..<labelEnd])
        let url = String(text[urlStart..<urlEnd]).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, !url.isEmpty else { return nil }
        return (label, url, text.index(after: urlEnd))
    }

    private static func parseEmphasis(
        _ text: String,
        at index: String.Index,
        depth: Int
    ) -> (inline: Inline, end: String.Index)? {
        let marker = text[index]

        if text[index...].hasPrefix("**") {
            let start = text.index(index, offsetBy: 2)
            if let close = text.range(of: "**", range: start..<text.endIndex) {
                let inner = String(text[start..<close.lowerBound])
                if !inner.isEmpty {
                    return (span(inner, depth: depth, plain: Inline.bold, nested: Inline.boldInlines), close.upperBound)
                }
            }
            return nil
        }

        if text[index...].hasPrefix("~~") {
            let start = text.index(index, offsetBy: 2)
            if let close = text.range(of: "~~", range: start..<text.endIndex) {
                let inner = String(text[start..<close.lowerBound])
                if !inner.isEmpty {
                    return (span(inner, depth: depth, plain: Inline.strikethrough, nested: Inline.strikeInlines), close.upperBound)
                }
            }
            return nil
        }

        if marker == "_" {
            let previous = index > text.startIndex ? text[text.index(before: index)] : " "
            guard !previous.isLetter, !previous.isNumber else { return nil }
        }

        let start = text.index(after: index)
        guard start < text.endIndex, !text[start].isWhitespace else { return nil }
        guard let close = text[start...].firstIndex(of: marker), close > start else { return nil }
        let inner = String(text[start..<close])
        guard !inner.isEmpty, !inner.hasSuffix(" ") else { return nil }
        return (span(inner, depth: depth, plain: Inline.italic, nested: Inline.italicInlines), text.index(after: close))
    }

    private static func span(
        _ inner: String,
        depth: Int,
        plain: (String) -> Inline,
        nested: ([Inline]) -> Inline
    ) -> Inline {
        let children = depth >= 3 ? [.text(inner)] : parseInlines(inner, depth: depth + 1)
        if children.count == 1, case .text(let value)? = children.first {
            return plain(value)
        }
        return nested(children)
    }

    // MARK: - Tables

    private static func parseTable(
        lines: [Substring],
        from index: Int
    ) -> (block: Block, next: Int)? {
        guard index + 1 < lines.count else { return nil }
        let headerLine = String(lines[index])
        let separatorLine = String(lines[index + 1])
        guard headerLine.contains("|"), separatorLine.contains("-") else { return nil }

        let headerCells = splitRow(headerLine)
        let separatorCells = splitRow(separatorLine)
        guard headerCells.count >= 2, headerCells.count == separatorCells.count else { return nil }

        var alignments: [TableAlignment] = []
        for cell in separatorCells {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            let core = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            let leading = trimmed.hasPrefix(":")
            let trailing = trimmed.hasSuffix(":")
            alignments.append(leading && trailing ? .center : trailing ? .trailing : .leading)
        }

        var rows: [[[Inline]]] = []
        var cursor = index + 2
        while cursor < lines.count {
            let raw = String(lines[cursor])
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.contains("|") else { break }
            var cells = splitRow(raw)
            guard cells.count > 1 else { break }
            if cells.count < headerCells.count {
                cells += Array(repeating: "", count: headerCells.count - cells.count)
            }
            if cells.count > headerCells.count {
                cells = Array(cells.prefix(headerCells.count))
            }
            rows.append(cells.map { inlines($0) })
            cursor += 1
        }

        return (
            .table(header: headerCells.map { inlines($0) }, rows: rows, alignments: alignments),
            cursor
        )
    }

    private static func splitRow(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var inCode = false
        var escaped = false

        for character in line.trimmingCharacters(in: .whitespaces) {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" {
                current.append(character)
                escaped = true
                continue
            }
            if character == "`" {
                inCode.toggle()
                current.append(character)
                continue
            }
            if character == "|" && !inCode {
                cells.append(current)
                current = ""
                continue
            }
            current.append(character)
        }
        cells.append(current)

        if cells.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeFirst() }
        if cells.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
