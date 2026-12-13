import Foundation

/// A named, saved Logcat filter in the same syntax as the search field.
public struct LogcatRule: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var query: String
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, query: String, isEnabled: Bool = false) {
        self.id = id
        self.name = name
        self.query = query
        self.isEnabled = isEnabled
    }

    /// Sample rules are saved with the name in the language active when they
    /// were created; show them in the current language instead.
    public var displayName: String {
        if name.isEmpty { return query }
        for key in LogcatRuleSet.sampleNameKeys {
            if name == key || AppLanguage.allCases.contains(where: { Localization.loadTable($0)[key] == name }) {
                return L(key)
            }
        }
        return name
    }
}

/// Saved base rules plus a master switch. Enabled rules are ANDed together and
/// with the custom search, so each one only ever removes lines.
public struct LogcatRuleSet: Codable, Equatable {
    public var isEnabled: Bool
    public var rules: [LogcatRule]

    public init(isEnabled: Bool = true, rules: [LogcatRule] = []) {
        self.isEnabled = isEnabled
        self.rules = rules
    }

    static let sampleNameKeys = ["Hide Common System Noise", "Warning and Above"]

    public static var samples: LogcatRuleSet {
        LogcatRuleSet(isEnabled: true, rules: [
            LogcatRule(name: L("Hide Common System Noise"),
                       query: "-tag~:^(chatty|OpenGLRenderer|Choreographer|HwBinder|hwservicemanager|ViewRootImpl)$"),
            LogcatRule(name: L("Warning and Above"), query: "level:W"),
        ])
    }

    public struct Compiled {
        public let queries: [LogcatQuery]
        /// Names of the rules that currently filter, in list order.
        public let activeNames: [String]
        /// Parse errors for every rule, enabled or not, so an editor can flag them.
        public let errors: [UUID: String]

        public var isEmpty: Bool { queries.isEmpty }

        public func matches(_ entry: LogcatEntry, context: LogcatQuery.Context = .init()) -> Bool {
            queries.allSatisfy { $0.matches(entry, context: context) }
        }
    }

    /// Invalid rules are skipped (and reported) rather than hiding every line.
    public func compile() -> Compiled {
        var queries: [LogcatQuery] = []
        var names: [String] = []
        var errors: [UUID: String] = [:]
        for rule in rules {
            switch LogcatQuery.parse(rule.query) {
            case .success(let query):
                if isEnabled && rule.isEnabled && !query.isEmpty {
                    queries.append(query)
                    names.append(rule.displayName)
                }
            case .failure(let error):
                errors[rule.id] = error.message
            }
        }
        return Compiled(queries: queries, activeNames: names, errors: errors)
    }
}
