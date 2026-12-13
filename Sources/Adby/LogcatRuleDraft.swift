#if os(macOS)
import Foundation
import AdbyCore

struct LogcatRuleDraft: Identifiable {
    let id = UUID()
    var condition: LogcatRuleCondition
    var append: Bool
    var targetID: UUID?
    var name: String
    var combination: LogcatRuleCondition.Combination = .and
    var enabled = true
    var enableBaseRules = false

    func preview(in rules: LogcatRuleSet) throws -> String {
        if append {
            guard let target = rules.rules.first(where: { $0.id == targetID }) else {
                throw DraftError.message(L("Select an existing Base Rule."))
            }
            do { try LogcatRuleCondition.validate(target.query) }
            catch { throw DraftError.message(L("Repair the existing rule before appending.") + " " + String(describing: error)) }
            return try condition.appending(to: target.query, using: combination)
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DraftError.message(L("Enter a rule name."))
        }
        return try condition.query()
    }

    func savedRules(from rules: LogcatRuleSet) throws -> LogcatRuleSet {
        let query = try preview(in: rules)
        var result = rules
        if append {
            guard let index = result.rules.firstIndex(where: { $0.id == targetID }) else {
                throw DraftError.message(L("Select an existing Base Rule."))
            }
            result.rules[index].query = query
        } else {
            result.rules.append(LogcatRule(name: name, query: query, isEnabled: enabled))
        }
        if enableBaseRules { result.isEnabled = true }
        return result
    }

    enum DraftError: Error, CustomStringConvertible {
        case message(String)
        var description: String { switch self { case .message(let text): return text } }
    }
}

extension AdbyModel {
    func saveLogcatRuleDraft(_ draft: LogcatRuleDraft) throws {
        // Resolve the ID and validate against current state, never a captured index.
        logcatRules = try draft.savedRules(from: logcatRules)
    }
}
#endif
