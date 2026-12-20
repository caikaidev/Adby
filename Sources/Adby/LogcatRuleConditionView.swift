#if os(macOS)
import SwiftUI
import AdbyCore

struct LogcatRuleConditionView: View {
    @EnvironmentObject private var model: AdbyModel
    @Environment(\.dismiss) private var dismiss
    @State var draft: LogcatRuleDraft
    @State private var saveError: String?

    private var preview: Result<String, Error> { Result { try draft.preview(in: model.logcatRules) } }
    private var willApply: Bool {
        (model.logcatRules.isEnabled || draft.enableBaseRules) &&
        (draft.append ? model.logcatRules.rules.first { $0.id == draft.targetID }?.isEnabled == true : draft.enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.append ? L("Add to Existing Base Rule…") : L("New Base Rule…")).font(.headline)
            Picker(L("Field"), selection: $draft.condition.field) {
                Text(L("Tag")).tag(LogcatRuleCondition.Field.tag)
                Text(L("Message")).tag(LogcatRuleCondition.Field.message)
            }
            Picker(L("Operator"), selection: $draft.condition.operation) {
                ForEach(LogcatRuleCondition.Operation.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Text(L("Equals is case-sensitive. Contains is case-insensitive. Regex is case-insensitive by default; (?-i) disables it."))
                .font(.caption).foregroundStyle(Theme.secondaryText)
            Text(L("Value"))
            TextEditor(text: $draft.condition.value).font(.system(.body, design: .monospaced))
                .frame(height: 75).border(Theme.separator)
            if draft.append {
                Picker(L("Base Rule"), selection: $draft.targetID) {
                    Text(L("Select an existing Base Rule.")).tag(nil as UUID?)
                    ForEach(model.logcatRules.rules) { Text($0.displayName).tag(Optional($0.id)) }
                }
                Picker(L("Combine"), selection: $draft.combination) {
                    Text(L("AND — narrow matches")).tag(LogcatRuleCondition.Combination.and)
                    Text(L("OR — broaden matches")).tag(LogcatRuleCondition.Combination.or)
                }
            } else {
                TextField(L("Rule name"), text: $draft.name)
                Toggle(L("Enable this rule"), isOn: $draft.enabled)
            }
            if !model.logcatRules.isEnabled {
                Toggle(L("Enable Base Rules on save"), isOn: $draft.enableBaseRules)
            }
            Text(willApply ? L("This rule will apply after saving.") : L("This rule will not apply until both the rule and Base Rules are enabled."))
                .font(.caption).foregroundStyle(Theme.secondaryText)
            Text(L("Condition Preview")).font(.headline)
            Text((try? draft.condition.query()) ?? L("Invalid")).textSelection(.enabled)
                .font(.system(.caption, design: .monospaced))
            Text(L("Full Query Preview")).font(.headline)
            ScrollView {
                switch preview {
                case .success(let text): Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                case .failure(let error): Text(String(describing: error)).foregroundStyle(Theme.danger)
                }
            }.font(.system(.caption, design: .monospaced)).frame(height: 85)
            if let saveError { Text(saveError).foregroundStyle(Theme.danger) }
            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) {
                    do { try model.saveLogcatRuleDraft(draft); dismiss() }
                    catch { saveError = String(describing: error) }
                }.keyboardShortcut(.defaultAction).disabled((try? preview.get()) == nil)
            }
        }.padding(20).frame(width: 560)
    }
}
#endif
