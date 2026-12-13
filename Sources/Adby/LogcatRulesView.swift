#if os(macOS)
import SwiftUI
import AdbyCore

/// Sheet for editing saved base rules. Edits apply live to the Logcat view.
struct LogcatRulesEditor: View {
    @EnvironmentObject private var model: AdbyModel
    @Environment(\.dismiss) private var dismiss
    var focusRuleID: UUID?
    var useInSearch: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: "Base Rules").font(AppFont.headline)
                Spacer()
                Toggle(L("Enable Base Rules"), isOn: $model.logcatRules.isEnabled)
                    .toggleStyle(.switch)
            }
            Text(L("Checked rules are combined (AND), then combined with the custom conditions in the search field. Each rule uses the same syntax as the search field, e.g. -tag~:^(chatty|HwBinder)$ or tag:OkHttp | message:timeout."))
                .font(AppFont.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if model.logcatRules.rules.isEmpty {
                            Text(L("No rules yet. Click “Add Rule”, or type a condition in the search field and choose “Save Current Search as Base Rule”."))
                                .font(AppFont.callout)
                                .foregroundStyle(Theme.secondaryText)
                        }
                        ForEach($model.logcatRules.rules) { $rule in
                            row($rule).id(rule.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onAppear { if let focusRuleID { proxy.scrollTo(focusRuleID, anchor: .bottom) } }
            }
            .frame(maxHeight: .infinity)
            Divider()
            HStack {
                Button {
                    model.addLogcatRule(name: L("New Rule"), query: "", enabled: true)
                } label: { Label(L("Add Rule"), systemImage: "plus") }
                Spacer()
                Text(summary).font(AppFont.caption).foregroundStyle(Theme.secondaryText)
                Button(L("Done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 680, height: 440)
        .font(AppFont.body)
    }

    private var summary: String {
        let compiled = model.compiledLogcatRules
        if !model.logcatRules.isEnabled { return L("Disabled") }
        return L("%@ active", compiled.activeNames.count)
            + (compiled.errors.isEmpty ? "" : " · " + L("%@ invalid", compiled.errors.count))
    }

    private func row(_ rule: Binding<LogcatRule>) -> some View {
        let error = model.compiledLogcatRules.errors[rule.wrappedValue.id]
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Toggle("", isOn: rule.isEnabled)
                    .labelsHidden()
                    .help(L("Apply this rule"))
                TextField(L("Name"), text: rule.name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                TextField(L("Filter, e.g. -tag:chatty"), text: rule.query)
                    .textFieldStyle(.roundedBorder)
                    .font(AppFont.mono)
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .stroke(error == nil ? Color.clear : Theme.danger, lineWidth: 1.5))
                Button { useInSearch(rule.wrappedValue.query) } label: { Image(systemName: "text.magnifyingglass") }
                    .buttonStyle(.borderless)
                    .disabled(rule.wrappedValue.query.isEmpty)
                    .help(L("Fill into the search field (as a custom condition)"))
                Button { model.deleteLogcatRule(rule.wrappedValue.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help(L("Delete rule"))
            }
            if let error {
                Text(L("%@ (this rule is not applied)", error))
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.danger)
                    .padding(.leading, 30)
            }
        }
        .opacity(model.logcatRules.isEnabled ? 1 : 0.6)
    }
}
#endif
