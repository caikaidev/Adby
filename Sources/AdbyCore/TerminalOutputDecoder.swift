#if os(macOS)
import Foundation

/// Turns an interactive Git/Hook byte stream into readable text.
///
/// Hook reviews are written for a terminal: colour sequences, carriage-return
/// progress updates and backspaces are common. The native review panel keeps
/// the text, not the terminal semantics. Output is line buffered so remote URLs
/// can be redacted before any line reaches the UI, even when a token spans two
/// reads.
public struct TerminalOutputDecoder: Sendable {
    public let limit: Int
    public private(set) var truncated = false

    private enum Escape: Sendable {
        case ground, escape, csi, osc, oscEscape, consumeOne
    }

    private var pending: [UInt8] = []
    private var escape = Escape.ground
    private var line = ""
    private var lines: [String] = []
    private var retained = 0
    private var pendingCarriageReturn = false
    private let lineCharacters: Int

    public init(limit: Int = 512 * 1_024) {
        self.limit = max(4_096, limit)
        // Leave room for the completed lines so a pathological single line
        // cannot retain the entire budget forever.
        lineCharacters = max(1_024, min(64 * 1_024, limit / 2))
    }

    public var byteCount: Int { retained + line.utf8.count }

    public var text: String {
        var result = lines.joined(separator: "\n")
        let current = GitActions.safeOutput(line)
        if !current.isEmpty {
            if !result.isEmpty { result += "\n" }
            result += current
        }
        return result
    }

    public mutating func reset() {
        pending.removeAll(keepingCapacity: false)
        escape = .ground
        line = ""
        lines.removeAll(keepingCapacity: false)
        retained = 0
        pendingCarriageReturn = false
        truncated = false
    }

    public mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        var bytes = pending
        bytes.append(contentsOf: data)
        let cut = Self.validPrefixEnd(bytes)
        pending = Array(bytes[cut...])
        guard cut > 0 else { return }
        let decoded = String(decoding: bytes[0..<cut], as: UTF8.self)
        for character in decoded {
            consume(character)
        }
    }

    private mutating func consume(_ character: Character) {
        if character == "\u{1B}" {
            escape = .escape
            return
        }
        if character == "\u{009B}" {
            escape = .csi
            return
        }
        switch escape {
        case .ground:
            break
        case .escape:
            switch character {
            case "[": escape = .csi
            case "]": escape = .osc
            case "(", ")", "#", "%": escape = .consumeOne
            default: escape = .ground
            }
            return
        case .consumeOne:
            escape = .ground
            return
        case .csi:
            // CSI ends at the first byte in 0x40...0x7E after the introducer.
            if let scalar = character.unicodeScalars.first, (0x40...0x7E).contains(scalar.value) {
                escape = .ground
            }
            return
        case .osc:
            if character == "\u{07}" { escape = .ground }
            else if character == "\u{1B}" { escape = .oscEscape }
            return
        case .oscEscape:
            escape = character == "\\" ? .ground : .osc
            return
        }

        switch character {
        case "\r\n":
            // Swift treats CRLF as one grapheme cluster.
            commitLine()
        case "\r":
            pendingCarriageReturn = true
        case "\n":
            commitLine()
        case "\u{08}", "\u{7F}":
            if !line.isEmpty { line.removeLast() }
        case "\t":
            appendVisible(character)
        default:
            if let scalar = character.unicodeScalars.first, scalar.value < 0x20 {
                break
            }
            appendVisible(character)
        }
    }

    private mutating func appendVisible(_ character: Character) {
        if pendingCarriageReturn {
            line = ""
            pendingCarriageReturn = false
        }
        line.append(character)
        if line.count > lineCharacters {
            line.removeFirst(line.count - lineCharacters)
            truncated = true
        }
    }

    private mutating func commitLine() {
        let sanitized = GitActions.safeOutput(line)
        lines.append(sanitized)
        retained += sanitized.utf8.count + 1
        line = ""
        pendingCarriageReturn = false
        while retained > limit, lines.count > 1 {
            let removed = lines.removeFirst()
            retained -= removed.utf8.count + 1
            truncated = true
        }
        guard retained > limit else { return }
        // A single trailing line can still exceed the cap; keep its tail.
        var value = lines[0]
        let budget = max(0, limit - 1)
        while value.utf8.count > budget, !value.isEmpty {
            value.removeFirst()
        }
        lines[0] = value
        retained = value.utf8.count + 1
        truncated = true
    }

    /// Returns the end of the valid UTF-8 prefix. A trailing incomplete
    /// multi-byte sequence stays pending for the next read.
    static func validPrefixEnd(_ bytes: [UInt8]) -> Int {
        var index = bytes.count - 1
        var trailing = 0
        while index >= 0, bytes[index] & 0xC0 == 0x80, trailing < 3 {
            index -= 1
            trailing += 1
        }
        guard index >= 0 else { return bytes.count }
        let lead = bytes[index]
        let expected: Int
        switch lead {
        case 0x00...0x7F: expected = 1
        case 0xC2...0xDF: expected = 2
        case 0xE0...0xEF: expected = 3
        case 0xF0...0xF4: expected = 4
        default: return bytes.count
        }
        return index + expected > bytes.count ? index : bytes.count
    }
}
#endif
