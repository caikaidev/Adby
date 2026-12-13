#if os(macOS)
import Foundation
import AdbyCore

/// Lifecycle of one prompt round. Derived from the transcript, never stored.
enum ACPTurnStatus: Equatable {
    case running
    case completed
    case cancelled
    case failed
}

/// One conversational turn: the user's prompt plus everything the agent
/// produced before the next prompt. Turns are derived on every render; the
/// transcript array stays the single source of truth (the review loop and the
/// session store read it directly).
struct ACPTurn {
    let id: UUID
    let title: String
    let question: String
    let status: ACPTurnStatus
    /// Index range into the transcript snapshot the turn was derived from.
    let range: Range<Int>
    let toolSummary: ToolActivitySummary
    /// First assistant entry after the last tool call — where the final
    /// answer starts, so completion can scroll the reader to it.
    let answerEntryID: UUID?
}

/// Pure derivation of turns from a transcript snapshot.
enum ACPTurnBuilder {
    static func turns(from transcript: [ACPConnectionModel.Entry], isPrompting: Bool) -> [ACPTurn] {
        guard !transcript.isEmpty else { return [] }
        let userIndices = transcript.indices.filter { transcript[$0].kind == .user }

        var result: [ACPTurn] = []
        // Entries before the first prompt (system notices, restored plans)
        // become a leading session-start turn.
        if userIndices.isEmpty {
            result.append(makeTurn(
                transcript, range: transcript.indices, anchorIndex: nil, isRunning: isPrompting
            ))
            return result
        }
        if let first = userIndices.first, first > 0 {
            result.append(makeTurn(
                transcript, range: 0..<first, anchorIndex: nil, isRunning: false
            ))
        }
        for (position, startIndex) in userIndices.enumerated() {
            let isLast = position + 1 == userIndices.count
            let endIndex = isLast ? transcript.count : userIndices[position + 1]
            result.append(makeTurn(
                transcript,
                range: startIndex..<endIndex,
                anchorIndex: startIndex,
                isRunning: isLast && isPrompting
            ))
        }
        return result
    }

    private static func makeTurn(
        _ transcript: [ACPConnectionModel.Entry],
        range: Range<Int>,
        anchorIndex: Int?,
        isRunning: Bool
    ) -> ACPTurn {
        let anchor = anchorIndex.map { transcript[$0] } ?? transcript[range.lowerBound]
        let hasUserAnchor = anchorIndex != nil
        let slice = Array(transcript[range])
        let summary = ToolActivitySummary(entries: slice)

        let status: ACPTurnStatus
        if isRunning {
            status = .running
        } else if anchor.turnStopReason == "cancelled" {
            status = .cancelled
        } else if anchor.turnStopReason == "error" {
            status = .failed
        } else {
            status = .completed
        }

        return ACPTurn(
            id: anchor.id,
            title: hasUserAnchor ? titleLine(anchor.text) : L("Session Start"),
            question: hasUserAnchor ? anchor.text : "",
            status: status,
            range: range,
            toolSummary: summary,
            answerEntryID: answerEntryID(in: slice)
        )
    }

    /// First line of the question, truncated for the strip and the header.
    static func titleLine(_ text: String) -> String {
        let first = text.split(separator: "\n", omittingEmptySubsequences: false)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > 60 else { return trimmed }
        return String(trimmed.prefix(60)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func answerEntryID(in entries: [ACPConnectionModel.Entry]) -> UUID? {
        let lastTool = entries.lastIndex { $0.kind == .tool }
        let searchStart = lastTool.map { entries.index(after: $0) } ?? entries.startIndex
        if let answer = entries[searchStart...].first(where: { $0.kind == .assistant }) {
            return answer.id
        }
        return entries.first(where: { $0.kind == .assistant })?.id
    }
}

/// Aggregated tool activity of one turn, e.g. "Read 8 files · Edited 3 files".
struct ToolActivitySummary: Equatable {
    var read = 0
    var edited = 0
    var executed = 0
    var searched = 0
    var fetched = 0
    var other = 0
    var failed = 0
    var failedEntryIDs: [UUID] = []

    var total: Int { read + edited + executed + searched + fetched + other }
    var hasFailed: Bool { failed > 0 }

    init(entries: [ACPConnectionModel.Entry]) {
        for entry in entries where entry.kind == .tool {
            switch entry.toolKind {
            case "read": read += 1
            case "edit": edited += 1
            case "execute": executed += 1
            case "search": searched += 1
            case "fetch": fetched += 1
            default: other += 1
            }
            if entry.toolStatus == "failed" {
                failed += 1
                failedEntryIDs.append(entry.id)
            }
        }
    }

    /// "Read 8 files · Edited 3 files · 1 failed", localized.
    var label: String {
        guard total > 0 else { return L("Tool Activity") }
        var parts: [String] = []
        if read > 0 { parts.append(L("Read %@ files", String(read))) }
        if edited > 0 { parts.append(L("Edited %@ files", String(edited))) }
        if executed > 0 { parts.append(L("Ran %@ commands", String(executed))) }
        if searched > 0 { parts.append(L("Searched %@ times", String(searched))) }
        if fetched > 0 { parts.append(L("Fetched %@ resources", String(fetched))) }
        if other > 0 { parts.append(L("%@ other tools", String(other))) }
        if failed > 0 { parts.append(L("%@ failed", String(failed))) }
        return parts.joined(separator: " · ")
    }
}

/// Splits a streaming markdown message into a stable prefix and an active
/// tail. The boundary is the last blank line outside an open code fence —
/// it belongs to neither side, since a paragraph-separator blank line adds
/// no block of its own. Rendering stable and tail separately therefore
/// matches rendering the whole text, while earlier paragraphs keep their
/// view identity (and selection) as the tail grows.
enum StreamSplit {
    static func split(_ text: String) -> (stable: String, tail: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var fenceOpen = false
        var lastBlank: Int? = nil
        for (index, raw) in lines.enumerated() {
            let line = String(raw)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                fenceOpen.toggle()
                continue
            }
            if line.trimmingCharacters(in: .whitespaces).isEmpty, !fenceOpen {
                lastBlank = index
            }
        }
        guard let lastBlank else {
            return ("", normalized)
        }
        let stable = lines[..<lastBlank].joined(separator: "\n")
        let tail = lines[(lastBlank + 1)...].joined(separator: "\n")
        return (stable, tail)
    }
}

/// Persists the complete output of a huge tool call to a temp file, so the
/// transcript only carries head and tail excerpts.
enum ToolOutputStore {
    static func url(for id: String) -> URL {
        let scalars = id.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
        }
        let name = String(String(scalars).prefix(80))
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("AdbyToolLogs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = name.isEmpty ? UUID().uuidString + ".log" : name + ".log"
        return directory.appendingPathComponent(file)
    }

    @discardableResult
    static func persist(_ text: String, id: String) -> URL {
        let url = url(for: id)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
#endif
