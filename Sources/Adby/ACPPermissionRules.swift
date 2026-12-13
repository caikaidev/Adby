#if os(macOS)
import Foundation

/// A user's explicit "always allow this tool" choice. Rules are scoped to the
/// project and agent that produced them so a different checkout never inherits
/// a broad permission by accident.
struct ACPPermissionRule: Codable, Equatable {
    var project: String
    var agent: String
    var title: String
    var kind: String

    func matches(project: String, agent: String, title: String, kind: String) -> Bool {
        guard self.project == project, self.agent == agent else { return false }
        if !self.title.isEmpty, self.title != title { return false }
        if !self.kind.isEmpty, self.kind != kind { return false }
        return true
    }
}

/// Small, bounded rule store. It deliberately does not persist rejections and
/// never creates a rule unless the user presses "Always Allow".
final class ACPPermissionRuleStore {
    static let defaultsKey = "adby.acp.permissionRules"
    static let capacity = 200

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var rules: [ACPPermissionRule] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let rules = try? JSONDecoder().decode([ACPPermissionRule].self, from: data) else {
            return []
        }
        return rules
    }

    func match(project: String, agent: String, title: String, kind: String) -> ACPPermissionRule? {
        rules.first { $0.matches(project: project, agent: agent, title: title, kind: kind) }
    }

    func add(_ rule: ACPPermissionRule) {
        var next = rules.filter {
            !($0.project == rule.project && $0.agent == rule.agent
              && $0.title == rule.title && $0.kind == rule.kind)
        }
        next.append(rule)
        if next.count > Self.capacity { next.removeFirst(next.count - Self.capacity) }
        persist(next)
    }

    func removeAll(project: String? = nil, agent: String? = nil) {
        let next = rules.filter { rule in
            if let project, rule.project != project { return true }
            if let agent, rule.agent != agent { return true }
            return false
        }
        persist(next)
    }

    private func persist(_ rules: [ACPPermissionRule]) {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
#endif
