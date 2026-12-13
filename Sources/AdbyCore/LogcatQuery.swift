import Foundation

/// Android Studio style Logcat filter, e.g. `tag~:^Ok level:W -message:heartbeat`.
///
/// Terms with the same key are ORed and different keys are ANDed (negated terms
/// are always ANDed), matching Android Studio. `&`, `|` and parentheses override
/// that. Consecutive bare words form one phrase, so plain searches behave as a
/// case-insensitive "line contains" just like before.
public struct LogcatQuery {
    public struct Context {
        public var selectedPackage: String?
        public var now: Date
        public init(selectedPackage: String? = nil, now: Date = Date()) {
            self.selectedPackage = selectedPackage
            self.now = now
        }
    }

    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public enum Kind: Equatable {
            case incomplete
            case invalid
        }

        public let message: String
        public let kind: Kind
        public var description: String { message }
        public var isIncomplete: Bool { kind == .incomplete }

        init(message: String, kind: Kind = .invalid) {
            self.message = message
            self.kind = kind
        }
    }

    /// UI-oriented parsing result. Incomplete input lets an editor keep showing the
    /// last valid filter without mistaking a half-typed term for a syntax failure.
    public enum ParseState {
        case valid(LogcatQuery)
        case incomplete(ParseError)
        case error(ParseError)

        public var query: LogcatQuery? {
            if case .valid(let query) = self { return query }
            return nil
        }

        public var error: ParseError? {
            switch self {
            case .valid: return nil
            case .incomplete(let error), .error(let error): return error
            }
        }
    }

    public static let empty = LogcatQuery(source: "", displayName: nil, root: .all([]))
    public static let keys = ["tag", "message", "package", "process", "pid", "level", "age", "is", "name"]

    public let source: String
    /// The last `name:` value (nil when empty). Naming a query never filters entries.
    public let displayName: String?
    let root: Node

    public var isEmpty: Bool {
        if case .all(let nodes) = root { return nodes.isEmpty }
        return false
    }

    public static func parse(_ source: String) -> Result<LogcatQuery, ParseError> {
        do {
            let tokens = try tokenize(source)
            var parser = Parser(tokens: tokens, source: source)
            let nameTerm = tokens.reversed().compactMap { token -> RawTerm? in
                guard case .term(let term) = token, term.key == "name" else { return nil }
                return term
            }.first
            let name = nameTerm?.value.isEmpty == false ? nameTerm?.value : nil
            return .success(LogcatQuery(source: source, displayName: name, root: try parser.parseQuery()))
        } catch let error as ParseError {
            return .failure(error)
        } catch {
            return .failure(ParseError(message: "\(error)"))
        }
    }

    public static func parseState(_ source: String) -> ParseState {
        switch parse(source) {
        case .success(let query):
            // Empty unquoted values are deliberately accepted by `parse` for source
            // compatibility, but are incomplete from an editor's perspective.
            if let tokens = try? tokenize(source), tokens.contains(where: {
                guard case .term(let term) = $0 else { return false }
                return !term.key.isEmpty && term.value.isEmpty && !term.quoted
            }) {
                return .incomplete(ParseError(message: L("A filter is missing next to & | ( )"), kind: .incomplete))
            }
            return .valid(query)
        case .failure(let error) where error.isIncomplete:
            return .incomplete(error)
        case .failure(let error):
            return .error(error)
        }
    }

    public func matches(_ entry: LogcatEntry, context: Context = Context()) -> Bool {
        root.evaluate(entry, context)
    }

    /// Ranges in `entry.raw` hit by positive text/tag/message terms.
    public func highlightRanges(in entry: LogcatEntry, limit: Int = 32) -> [NSRange] {
        var ranges: [NSRange] = []
        root.collectHighlights(entry, into: &ranges, limit: limit)
        return ranges
    }

    // MARK: - Model

    enum Field { case line, tag, message, package, process }

    enum Matcher {
        case contains(String)
        case exact(String)
        case regex(NSRegularExpression)

        func matches(_ value: String) -> Bool {
            switch self {
            case .contains(let needle): return value.range(of: needle, options: .caseInsensitive) != nil
            case .exact(let expected): return value == expected
            case .regex(let regex):
                return regex.firstMatch(in: value, range: NSRange(value.startIndex..<value.endIndex, in: value)) != nil
            }
        }

        func ranges(in text: NSString, within range: NSRange, limit: Int) -> [NSRange] {
            switch self {
            case .contains(let needle):
                var found: [NSRange] = []
                var search = range
                while found.count < limit, search.length > 0 {
                    let hit = text.range(of: needle, options: .caseInsensitive, range: search)
                    guard hit.location != NSNotFound, hit.length > 0 else { break }
                    found.append(hit)
                    let next = hit.location + hit.length
                    search = NSRange(location: next, length: range.location + range.length - next)
                }
                return found
            case .exact(let expected):
                return text.substring(with: range) == expected ? [range] : []
            case .regex(let regex):
                return regex.matches(in: text as String, range: range).prefix(limit)
                    .map(\.range).filter { $0.length > 0 }
            }
        }
    }

    enum Predicate {
        case string(Field, Matcher)
        case mine
        case pid(Int)
        case level(Int)
        case age(TimeInterval)
        case crash
        case stacktrace
    }

    indirect enum Node {
        case term(Predicate, negated: Bool)
        case all([Node])
        case any([Node])

        func evaluate(_ e: LogcatEntry, _ c: Context) -> Bool {
            switch self {
            case .all(let nodes): return nodes.allSatisfy { $0.evaluate(e, c) }
            case .any(let nodes): return nodes.contains { $0.evaluate(e, c) }
            case .term(let predicate, let negated): return predicate.evaluate(e, c) != negated
            }
        }

        func collectHighlights(_ e: LogcatEntry, into ranges: inout [NSRange], limit: Int) {
            switch self {
            case .all(let nodes), .any(let nodes):
                for node in nodes where ranges.count < limit { node.collectHighlights(e, into: &ranges, limit: limit) }
            case .term(.string(let field, let matcher), negated: false):
                let scope: NSRange?
                switch field {
                case .line: scope = NSRange(location: 0, length: (e.raw as NSString).length)
                case .tag: scope = e.tagRange
                case .message: scope = e.messageRange
                case .package, .process: scope = nil
                }
                if let scope {
                    ranges += matcher.ranges(in: e.raw as NSString, within: scope, limit: limit - ranges.count)
                }
            case .term:
                break
            }
        }
    }

    // MARK: - Tokenizer

    enum Op { case contains, exact, regex }

    struct RawTerm {
        var key: String       // "" for free text
        var op: Op
        var negated: Bool
        var value: String
        var quoted: Bool
        var range: Range<String.Index>
        var isPlainWord: Bool { key.isEmpty && op == .contains && !negated && !quoted }
    }

    enum Token {
        case lparen, rparen, and, or
        case term(RawTerm)
    }

    static func tokenize(_ s: String) throws -> [Token] {
        var tokens: [Token] = []
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c.isWhitespace { i = s.index(after: i); continue }
            if c == "(" { tokens.append(.lparen); i = s.index(after: i); continue }
            if c == ")" { tokens.append(.rparen); i = s.index(after: i); continue }
            if c == "|" || c == "&" {
                tokens.append(c == "|" ? .or : .and)
                while i < s.endIndex, s[i] == c { i = s.index(after: i) }
                continue
            }
            let start = i
            var term = RawTerm(key: "", op: .contains, negated: false, value: "", quoted: false, range: start..<start)
            // Optional `-key:`, `key~:`, `key=:` or bare `~:` prefix.
            var j = i
            var negated = false
            if s[j] == "-" { negated = true; j = s.index(after: j) }
            let keyStart = j
            while j < s.endIndex, s[j].isLetter { j = s.index(after: j) }
            let key = s[keyStart..<j].lowercased()
            let tail = s[j...]
            let op: Op? = tail.hasPrefix(":") ? .contains : tail.hasPrefix("~:") ? .regex : tail.hasPrefix("=:") ? .exact : nil
            if let op, keys.contains(key) || (key.isEmpty && op == .regex) {
                term.key = key
                term.op = op
                term.negated = negated
                i = s.index(j, offsetBy: op == .contains ? 1 : 2)
            }
            if i < s.endIndex, s[i] == "\"" {
                i = s.index(after: i)
                var value = ""
                var closed = false
                while i < s.endIndex {
                    let ch = s[i]
                    i = s.index(after: i)
                    if ch == "\\", i < s.endIndex, s[i] == "\"" || s[i] == "\\" {
                        // Regex values keep `\\\\` as an escaped backslash.
                        if term.op == .regex && s[i] == "\\" { value.append("\\") }
                        value.append(s[i])
                        i = s.index(after: i)
                    } else if ch == "\"" {
                        closed = true
                        break
                    } else {
                        value.append(ch)
                    }
                }
                guard closed else { throw ParseError(message: L("Missing closing quote \""), kind: .incomplete) }
                term.value = value
                term.quoted = true
            } else {
                // A `)` closes the term only when it is unbalanced, so `tag~:(Ok|Retro)` works.
                var depth = 0
                let valueStart = i
                while i < s.endIndex, !s[i].isWhitespace {
                    let ch = s[i]
                    if ch == "\\" {
                        i = s.index(after: i)
                        if i < s.endIndex { i = s.index(after: i) }
                        continue
                    }
                    if ch == "(" { depth += 1 }
                    if ch == ")" {
                        if depth == 0 { break }
                        depth -= 1
                    }
                    i = s.index(after: i)
                }
                term.value = String(s[valueStart..<i])
            }
            term.range = start..<i
            tokens.append(.term(term))
        }
        return tokens
    }

    // MARK: - Parser

    struct Parser {
        let tokens: [Token]
        let source: String
        var index = 0

        mutating func parseQuery() throws -> Node {
            if tokens.isEmpty { return .all([]) }
            let node = try parseOr()
            if index < tokens.count { throw ParseError(message: L("Unexpected )")) }
            return node
        }

        private var peek: Token? { index < tokens.count ? tokens[index] : nil }

        private mutating func parseOr() throws -> Node {
            var parts = [try parseAnd()]
            while case .or? = peek {
                index += 1
                parts.append(try parseAnd())
            }
            return parts.count == 1 ? parts[0] : .any(parts)
        }

        private mutating func parseAnd() throws -> Node {
            var parts = [try parseSequence()]
            while case .and? = peek {
                index += 1
                parts.append(try parseSequence())
            }
            return parts.count == 1 ? parts[0] : .all(parts)
        }

        private enum Item { case raw(RawTerm), group(Node) }

        private mutating func parseSequence() throws -> Node {
            var items: [Item] = []
            loop: while let token = peek {
                switch token {
                case .or, .and, .rparen:
                    break loop
                case .lparen:
                    index += 1
                    let inner = try parseOr()
                    guard case .rparen? = peek else {
                        throw ParseError(message: L("Missing )"), kind: peek == nil ? .incomplete : .invalid)
                    }
                    index += 1
                    items.append(.group(inner))
                case .term(let term):
                    index += 1
                    // Adjacent plain words become one phrase spanning the original text.
                    if term.isPlainWord, case .raw(var previous)? = items.last, previous.isPlainWord,
                       index >= 2, case .term = tokens[index - 2] {
                        previous.range = previous.range.lowerBound..<term.range.upperBound
                        previous.value = String(source[previous.range])
                        items[items.count - 1] = .raw(previous)
                    } else {
                        items.append(.raw(term))
                    }
                }
            }
            if items.isEmpty {
                throw ParseError(message: L("A filter is missing next to & | ( )"),
                                 kind: peek == nil ? .incomplete : .invalid)
            }

            var grouped: [(key: String?, nodes: [Node])] = []
            for item in items {
                switch item {
                case .group(let node):
                    grouped.append((nil, [node]))
                case .raw(let term):
                    guard let node = try LogcatQuery.compile(term) else { continue }
                    if !term.negated, let slot = grouped.firstIndex(where: { $0.key == term.key }) {
                        grouped[slot].nodes.append(node)
                    } else {
                        grouped.append((term.negated ? nil : term.key, [node]))
                    }
                }
            }
            let nodes = grouped.map { $0.nodes.count == 1 ? $0.nodes[0] : Node.any($0.nodes) }
            return nodes.count == 1 ? nodes[0] : .all(nodes)
        }
    }

    // MARK: - Compilation

    static let levelOrder = ["V", "D", "I", "W", "E", "F", "S"]
    private static let levelNames = ["verbose": "V", "debug": "D", "info": "I", "warn": "W", "warning": "W",
                                     "error": "E", "fatal": "F", "assert": "F", "silent": "S"]
    private static let stacktracePattern = try! NSRegularExpression(
        pattern: #"^\s*(at [\w$.<>\[\]/-]+\(|Caused by: |Suppressed: |\.\.\. \d+ more|#\d+ pc )"#)

    /// Returns nil for an empty value, so a half-typed `tag:` does not filter anything.
    static func compile(_ term: RawTerm) throws -> Node? {
        let value = term.value
        if value.isEmpty && !term.quoted { return nil }
        let label = term.key + (term.op == .regex ? "~:" : term.op == .exact ? "=:" : ":")

        func matcher() throws -> Matcher {
            switch term.op {
            case .contains: return .contains(value)
            case .exact: return .exact(value)
            case .regex:
                do { return .regex(try NSRegularExpression(pattern: value, options: [.caseInsensitive])) }
                catch { throw ParseError(message: L("Invalid regex: %@", label + value)) }
            }
        }
        func requireContains() throws {
            if term.op != .contains { throw ParseError(message: L("%@ does not support ~: or =:", term.key)) }
        }

        let predicate: Predicate
        switch term.key {
        case "": predicate = .string(.line, try matcher())
        case "tag": predicate = .string(.tag, try matcher())
        case "message": predicate = .string(.message, try matcher())
        case "process": predicate = .string(.process, try matcher())
        case "package":
            predicate = term.op == .contains && value.lowercased() == "mine" ? .mine : .string(.package, try matcher())
        case "pid":
            guard term.op != .regex, let pid = Int(value) else { throw ParseError(message: L("pid needs a number, e.g. pid:1234")) }
            predicate = .pid(pid)
        case "level":
            try requireContains()
            let letter = levelNames[value.lowercased()] ?? value.uppercased()
            guard let index = levelOrder.firstIndex(of: letter) else {
                throw ParseError(message: L("level supports only V/D/I/W/E/F or verbose…fatal"))
            }
            predicate = .level(index)
        case "age":
            try requireContains()
            let units: [Character: TimeInterval] = ["s": 1, "m": 60, "h": 3600, "d": 86400]
            guard let unit = value.last.flatMap({ units[$0] }), let amount = Double(value.dropLast()), amount >= 0 else {
                throw ParseError(message: L("age must be a number followed by s/m/h/d, e.g. age:5m"))
            }
            predicate = .age(amount * unit)
        case "is":
            try requireContains()
            switch value.lowercased() {
            case "crash": predicate = .crash
            case "stacktrace": predicate = .stacktrace
            default: throw ParseError(message: L("is supports only crash or stacktrace"))
            }
        case "name":
            return nil
        default:
            throw ParseError(message: L("Unknown filter key %@", term.key))
        }
        return .term(predicate, negated: term.negated)
    }
}

extension LogcatQuery.Predicate {
    func evaluate(_ e: LogcatEntry, _ c: LogcatQuery.Context) -> Bool {
        switch self {
        case .string(let field, let matcher):
            let value: String?
            switch field {
            case .line: value = e.raw
            case .tag: value = e.tag
            case .message: value = e.message
            case .package: value = e.associatedPackage
            case .process: value = e.processName
            }
            return value.map(matcher.matches) ?? false
        case .mine:
            guard let selected = c.selectedPackage, !selected.isEmpty else { return false }
            return e.associatedPackage == selected
        case .pid(let pid):
            return e.pid == pid
        case .level(let minimum):
            guard let level = e.level, let index = LogcatQuery.levelOrder.firstIndex(of: level) else { return false }
            return index >= minimum
        case .age(let seconds):
            guard let timestamp = e.deviceTimestamp else { return false }
            return c.now.timeIntervalSince(timestamp) <= seconds
        case .crash:
            let tag = e.tag ?? ""
            let level = e.level ?? ""
            return level == "F" ||
                (tag == "AndroidRuntime" && level == "E") ||
                (tag == "DEBUG" && level == "E") ||
                (tag == "libc" && e.message.contains("Fatal signal")) ||
                (tag == "ActivityManager" && e.message.hasPrefix("ANR in"))
        case .stacktrace:
            let message = e.message
            return LogcatQuery.stacktracePattern.firstMatch(
                in: message, range: NSRange(message.startIndex..<message.endIndex, in: message)) != nil
        }
    }
}
