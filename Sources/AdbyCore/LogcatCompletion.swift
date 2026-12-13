import Foundation

/// Which Logcat query field the caret is completing.
public enum LogcatCompletionField: Equatable, Sendable {
    case freeText
    case tag
    case message
    case package
    case process
    case pid
    case level
    case age
    case kind
    case name
}

/// The token under the caret: `tag:Net` becomes field `.tag`, prefix `tag:`,
/// value `Net`. A negated `-tag:Net` keeps the `-` in the prefix so suggestions
/// stay negated.
public struct LogcatCompletionToken: Equatable, Sendable {
    public let field: LogcatCompletionField
    /// Text that precedes the value, including `-` and the key, e.g. `-tag=:`.
    public let prefix: String
    /// Operator suffix without the colon: `""`, `"="` or `"~"`.
    public let op: String
    public let value: String
    public let negated: Bool

    public init(field: LogcatCompletionField, prefix: String, op: String, value: String, negated: Bool) {
        self.field = field
        self.prefix = prefix
        self.op = op
        self.value = value
        self.negated = negated
    }
}

/// Values discovered in the logs the editor may suggest for a field.
public struct LogcatCompletionVocabulary: Equatable, Sendable {
    public var tags: [String]
    public var packages: [String]
    public var processes: [String]
    public var pids: [String]
    public var names: [String]
    public var history: [String]

    public init(tags: [String] = [], packages: [String] = [], processes: [String] = [],
                pids: [String] = [], names: [String] = [], history: [String] = []) {
        self.tags = tags
        self.packages = packages
        self.processes = processes
        self.pids = pids
        self.names = names
        self.history = history
    }

    public static let empty = LogcatCompletionVocabulary()

    /// Counts values in `entries` (oldest first). More frequent values rank
    /// first, then names sort case-insensitively so the list is deterministic.
    public static func build(from entries: some Sequence<LogcatEntry>, limit: Int = 200) -> LogcatCompletionVocabulary {
        var tags: [String: Int] = [:]
        var packages: [String: Int] = [:]
        var processes: [String: Int] = [:]
        var pids: [String: Int] = [:]
        for entry in entries {
            if let tag = entry.tag, !tag.isEmpty { tags[tag, default: 0] += 1 }
            if let package = entry.associatedPackage, !package.isEmpty { packages[package, default: 0] += 1 }
            if let process = entry.processName, !process.isEmpty { processes[process, default: 0] += 1 }
            if let pid = entry.pid { pids[String(pid), default: 0] += 1 }
        }
        func ranked(_ counts: [String: Int]) -> [String] {
            guard limit > 0 else { return [] }
            return counts.keys.sorted { lhs, rhs in
                let left = counts[lhs] ?? 0, right = counts[rhs] ?? 0
                if left != right { return left > right }
                let leftLower = lhs.lowercased(), rightLower = rhs.lowercased()
                if leftLower != rightLower { return leftLower < rightLower }
                return lhs < rhs
            }.prefix(limit).map { $0 }
        }
        return LogcatCompletionVocabulary(tags: ranked(tags), packages: ranked(packages),
                                          processes: ranked(processes), pids: ranked(pids))
    }

    /// Appends values that are not already present, keeping the existing order.
    public mutating func appendMissing(packages extraPackages: [String], processes extraProcesses: [String]) {
        packages.appendMissing(extraPackages)
        processes.appendMissing(extraProcesses)
    }
}

private extension Array where Element == String {
    mutating func appendMissing(_ extra: [String]) {
        var seen = Set(self)
        for value in extra where !value.isEmpty && seen.insert(value).inserted {
            append(value)
        }
    }
}

public enum LogcatCompletion {
    /// Static syntax tokens offered before a field key is typed.
    public static let fieldTokens = ["tag:", "tag=:", "tag~:", "message:", "message~:", "package:",
                                     "package:mine", "process:", "pid:", "level:", "age:", "is:", "name:"]
    public static let levelValues = ["V", "D", "I", "W", "E", "F"]
    public static let ageValues = ["30s", "1m", "5m", "10m", "30m", "1h", "6h", "1d"]
    public static let kindValues = ["crash", "stacktrace"]
    public static let maximumCandidates = 40

    private static let boundaries: Set<Character> = [" ", "\t", "\n", "(", ")", "&", "|"]

    /// Parses the token that ends at the caret (the text between the last
    /// separator and the caret).
    public static func token(in text: String) -> LogcatCompletionToken {
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            if boundaries.contains(text[index]) { start = text.index(after: index) }
            index = text.index(after: index)
        }
        var raw = String(text[start...])
        var negated = false
        if raw.hasPrefix("-") { negated = true; raw.removeFirst() }

        func freeText(_ value: String) -> LogcatCompletionToken {
            LogcatCompletionToken(field: .freeText, prefix: negated ? "-" : "", op: "",
                                   value: value, negated: negated)
        }
        guard let colon = raw.lastIndex(of: ":") else { return freeText(raw) }

        var key = String(raw[raw.startIndex..<colon])
        var op = ""
        if key.hasSuffix("=") || key.hasSuffix("~") { op = String(key.removeLast()) }
        let field: LogcatCompletionField?
        switch key.lowercased() {
        case "tag": field = .tag
        case "message": field = .message
        case "package": field = .package
        case "process": field = .process
        case "pid": field = .pid
        case "level": field = .level
        case "age": field = .age
        case "is": field = .kind
        case "name": field = .name
        default: field = nil
        }
        guard let field else { return freeText(raw) }
        let value = String(raw[raw.index(after: colon)...])
        return LogcatCompletionToken(field: field, prefix: (negated ? "-" : "") + key + op + ":",
                                      op: op, value: value, negated: negated)
    }

    /// Full candidate tokens (including the field prefix) for the token under
    /// the caret. Only values that belong to the field are offered, so typing
    /// `tag:age:1h` never suggests an `age:` preset.
    public static func candidates(for token: LogcatCompletionToken,
                                  vocabulary: LogcatCompletionVocabulary,
                                  limit: Int = maximumCandidates) -> [String] {
        guard !token.value.contains(where: { $0.isWhitespace }) else { return [] }
        let values: [String]
        switch token.field {
        case .freeText:
            values = fieldTokens + vocabulary.history
        case .message:
            return []
        case .tag:
            values = vocabulary.tags
        case .package:
            values = vocabulary.packages + ["mine"]
        case .process:
            values = vocabulary.processes
        case .pid:
            guard token.op.isEmpty else { return [] }
            values = vocabulary.pids
        case .level:
            guard token.op.isEmpty else { return [] }
            values = levelValues
        case .age:
            guard token.op.isEmpty else { return [] }
            values = ageValues
        case .kind:
            guard token.op.isEmpty else { return [] }
            values = kindValues
        case .name:
            values = vocabulary.names + vocabulary.history
        }

        var seen = Set<String>()
        let unique = values.filter { !$0.isEmpty && seen.insert($0).inserted }
        let needle = token.value.hasPrefix("\"") ? String(token.value.dropFirst()) : token.value
        let anchored: [String]
        let contains: [String]
        if needle.isEmpty {
            anchored = unique
            contains = []
        } else {
            anchored = unique.filter { $0.range(of: needle, options: [.caseInsensitive, .anchored]) != nil }
            contains = unique.filter {
                $0.range(of: needle, options: [.caseInsensitive, .anchored]) == nil &&
                $0.range(of: needle, options: [.caseInsensitive]) != nil
            }
        }
        let ordered = anchored + contains
        return (limit > 0 ? Array(ordered.prefix(limit)) : ordered).map { token.prefix + $0 }
    }
}
