import Foundation

public struct LogcatRuleCondition {
    public enum Field: String, CaseIterable { case tag, message }
    public enum Operation: String, CaseIterable {
        case equals, notEquals, contains, notContains, regex, notRegex
        public var title: String {
            switch self {
            case .equals: return L("Equals")
            case .notEquals: return L("Does not equal")
            case .contains: return L("Contains")
            case .notContains: return L("Does not contain")
            case .regex: return L("Matches regex")
            case .notRegex: return L("Does not match regex")
            }
        }
        public var isRegex: Bool { self == .regex || self == .notRegex }
    }
    public enum Combination: String, CaseIterable { case and = "&", or = "|" }
    public var field: Field
    public var operation: Operation
    public var value: String

    public init(field: Field, operation: Operation, value: String) {
        self.field = field
        self.operation = operation
        self.value = value
    }

    public func query() throws -> String {
        let escaped: String
        if operation.isRegex {
            // The existing tokenizer preserves regex backslash pairs. Encode
            // quotes as regex hex escapes, not as string-literal escapes.
            _ = try NSRegularExpression(pattern: value, options: [.caseInsensitive])
            // Expand ICU quoted-literal regions first: a hex escape inside
            // \Q...\E would otherwise become literal text instead of a quote.
            let characters = Array(value)
            var normalized = ""
            var index = 0
            while index < characters.count {
                if characters[index] == "\\", index + 1 < characters.count {
                    if characters[index + 1] == "Q" {
                        index += 2
                        var literal = ""
                        while index < characters.count {
                            if characters[index] == "\\", index + 1 < characters.count,
                               characters[index + 1] == "E" {
                                index += 2
                                break
                            }
                            literal.append(characters[index])
                            index += 1
                        }
                        // Scalar escapes also stay literal inside character
                        // classes and under extended-mode whitespace/comments.
                        normalized += literal.unicodeScalars.map {
                            "\\x{\(String($0.value, radix: 16))}"
                        }.joined()
                    } else {
                        normalized.append(characters[index])
                        normalized.append(characters[index + 1])
                        index += 2
                    }
                } else {
                    normalized.append(characters[index])
                    index += 1
                }
            }
            var encoded = ""
            for character in normalized {
                if character == "\"" {
                    let slashes = encoded.reversed().prefix(while: { $0 == "\\" }).count
                    if slashes % 2 == 1 { encoded.removeLast() }
                    encoded += "\\x{22}"
                } else {
                    encoded.append(character)
                }
            }
            escaped = encoded
        } else {
            escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        }
        let negative = [.notEquals, .notContains, .notRegex].contains(operation) ? "-" : ""
        let op = operation.isRegex ? "~:" : ([.equals, .notEquals].contains(operation) ? "=:" : ":")
        let result = "\(negative)\(field.rawValue)\(op)\"\(escaped)\""
        try Self.validate(result)
        return result
    }

    public static func validate(_ query: String) throws {
        if let error = LogcatQuery.parseState(query).error { throw error }
    }

    public func appending(to original: String, using combination: Combination) throws -> String {
        try Self.validate(original)
        let condition = try query()
        let result = original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? condition : "(\(original)) \(combination.rawValue) (\(condition))"
        try Self.validate(result)
        return result
    }
}
