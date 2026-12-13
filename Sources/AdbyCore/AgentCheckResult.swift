#if os(macOS)
import Foundation

/// Machine-readable /tap-check result, read from `check-result.json` in the
/// review outbox folder (see docs/check-result-contract.md). Parsing is
/// deliberately forgiving: an unknown verdict is kept verbatim, unknown gate
/// names are listed as-is, and anything that does not match the v1 contract —
/// wrong schemaVersion, malformed JSON, missing verdict — makes the whole
/// parse fail so the caller can fall back to the agent transcript.
public struct AgentCheckResult: Equatable, Sendable {
    public static let fileName = "check-result.json"
    public static let schemaVersion = 1

    public enum GateState: String, Sendable {
        case passed, failed, skipped
    }

    public struct Gate: Equatable, Sendable {
        public let name: String
        public let state: GateState
    }

    /// Verdict string as written; v1 vocabulary is fixed / not_fixed /
    /// partially_fixed / blocked / not_reproduced, but anything non-empty is
    /// preserved for display.
    public let verdict: String
    public let gates: [Gate]
    /// Whether the originally reported failure was reproduced before the fix.
    public let redReproduced: Bool?
    /// Path of the feedback ZIP, relative to the outbox folder.
    public let feedbackZip: String?
    /// Path of the evidence summary, relative to the outbox folder.
    public let evidence: String?
    public let summary: String?
    public let timestamp: String?
    /// True when this was recovered from the agent transcript instead of the
    /// contract file; gates and file-relative fields are absent then.
    public let fromTranscript: Bool

    /// Strict v1 parse: nil on malformed JSON, a foreign schemaVersion, a
    /// missing or empty verdict, or gate entries that use unknown states.
    public static func parse(data: Data) -> AgentCheckResult? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["schemaVersion"] as? Int) == schemaVersion,
              let verdict = object["verdict"] as? String,
              !verdict.isEmpty else { return nil }
        return AgentCheckResult(verdict: verdict,
                                gates: parseGates(object["gates"]),
                                redReproduced: object["redReproduction"] as? Bool,
                                feedbackZip: object["feedbackZip"] as? String,
                                evidence: object["evidence"] as? String,
                                summary: object["summary"] as? String,
                                timestamp: object["timestamp"] as? String,
                                fromTranscript: false)
    }

    /// Accepts both the array form ([{name, state}]) and the map form
    /// ({name: state}). Entries with unknown names are kept; entries without a
    /// recognizable state are dropped.
    private static func parseGates(_ value: Any?) -> [Gate] {
        var gates: [Gate] = []
        if let list = value as? [[String: Any]] {
            for item in list {
                guard let name = item["name"] as? String,
                      let raw = item["state"] as? String,
                      let state = GateState(rawValue: raw) else { continue }
                gates.append(Gate(name: name, state: state))
            }
        } else if let map = value as? [String: String] {
            for (name, raw) in map.sorted(by: { $0.key < $1.key }) {
                guard let state = GateState(rawValue: raw) else { continue }
                gates.append(Gate(name: name, state: state))
            }
        }
        return gates
    }

    /// Transcript fallback: scans newest-first for a verdict word, accepting
    /// any case and ` `, `_` or `-` separators (the skills print uppercase
    /// states such as NOT_REPRODUCED). The matched line becomes the summary.
    public static func fromTranscriptTail(_ texts: [String]) -> AgentCheckResult? {
        // Longest alternatives first so "not fixed" never degrades to "fixed".
        // The v3.9 skills also finish with passed / failed / inconclusive
        // (tap-check terminals) — recognize the full contract vocabulary.
        let pattern = try? NSRegularExpression(
            pattern: #"(?i)\b(partially[ _-]?fixed|not[ _-]?reproduced|not[ _-]?fixed|inconclusive|blocked|passed|failed|fixed)\b"#)
        for text in texts.reversed() {
            let ns = text as NSString
            let matches = pattern?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? []
            guard let match = matches.last else { continue }
            let word = ns.substring(with: match.range(at: 1))
            return AgentCheckResult(verdict: canonical(word),
                                    gates: [], redReproduced: nil, feedbackZip: nil,
                                    evidence: nil,
                                    summary: summaryLine(text, verdictRange: match.range),
                                    timestamp: nil, fromTranscript: true)
        }
        return nil
    }

    private static func canonical(_ word: String) -> String {
        let compact = word.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        switch compact {
        case "fixed": return "fixed"
        case "partiallyfixed": return "partially_fixed"
        case "notfixed": return "not_fixed"
        case "blocked": return "blocked"
        case "notreproduced": return "not_reproduced"
        case "passed": return "passed"
        case "failed": return "failed"
        case "inconclusive": return "inconclusive"
        default: return word
        }
    }

    private static func summaryLine(_ text: String, verdictRange: NSRange) -> String? {
        var offset = 0
        var matched: String?
        for line in text.components(separatedBy: "\n") {
            let length = (line as NSString).length
            if NSIntersectionRange(NSRange(location: offset, length: length), verdictRange).length > 0 {
                matched = line
            }
            offset += length + 1
        }
        return matched
    }
}
#endif
