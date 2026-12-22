#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

struct LogcatPanel: View {
    @EnvironmentObject private var model: AdbyModel
    @StateObject private var history = LogcatHistoryStore()
    @State private var search = ""
    @State private var queryFocusRequest = 0
    @State private var query = LogcatQuery.empty
    @State private var queryInput: QueryInput = .valid
    @State private var showQueryHelp = false
    @State private var showHistory = false
    @State private var showRulesEditor = false
    @State private var ruleDraft: LogcatRuleDraft?
    @State private var editorFocusRuleID: UUID?
    @State private var frozenEntries: [LogcatEntry]?
    @State private var frozenAtLineCount = 0
    @State private var logLevel = "ALL"
    @State private var onlyApp = true
    @State private var autoScroll = true
    @State private var debugOnly = true
    @State private var selectedProcessName = ""
    @AppStorage("adby.logcatFormat") private var formatRaw = LogcatTableFormat.standard.rawValue
    @AppStorage("adby.logcatSoftWrap") private var softWrap = false
    @AppStorage("adby.logcatColumns") private var columnsData = Data()
    @AppStorage(LogcatPreferences.fontSizeKey) private var storedFontSize = LogcatPreferences.defaultFontSize
    @State private var columns = LogcatColumn.standardDefaults

    private enum QueryInput {
        case valid
        case incomplete(String)
        case error(String)

        var message: String? {
            switch self {
            case .valid: return nil
            case .incomplete(let message), .error(let message): return message
            }
        }
        var isError: Bool { if case .error = self { return true }; return false }
        var isIncomplete: Bool { if case .incomplete = self { return true }; return false }
    }

    private var format: LogcatTableFormat { LogcatTableFormat(rawValue: formatRaw) ?? .standard }
    private var fontSize: Double { LogcatPreferences.normalizedFontSize(storedFontSize) }
    private var sourceEntries: [LogcatEntry] { frozenEntries ?? model.logEntries }
    private var visibleLogs: [LogcatEntry] {
        model.filterLogEntries(sourceEntries, query: query, minimumLevel: logLevel,
                               onlyApp: onlyApp, processName: selectedProcessName)
    }

    private static var levels: [(tag: String, title: String, short: String)] { [
        ("ALL", L("All"), L("All")), ("V", "VERBOSE+", "V+"), ("D", "DEBUG+", "D+"),
        ("I", "INFO+", "I+"), ("W", "WARN+", "W+"), ("E", "ERROR+", "E+"), ("F", "FATAL+", "F+")
    ] }

    var body: some View {
        VStack(spacing: 0) {
            let logs = visibleLogs
            ViewThatFits(in: .horizontal) {
                controls
                ScrollView(.horizontal) { controls.fixedSize(horizontal: true, vertical: false) }
                    .scrollIndicators(.hidden).frame(height: 34)
            }
            searchRow(completionProvider(for: logs))
            inlineStatus
            Divider()
            LogcatTableView(entries: logs, highlight: query, format: format, columns: columns,
                            softWrap: softWrap, fontSize: fontSize, follow: autoScroll && frozenEntries == nil,
                            onFollowChange: { if !$0 { autoScroll = false } },
                            onQuery: addQueryCondition,
                            onRule: { ruleDraft = $0 })
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .overlay { if logs.isEmpty { pausedEmptyState } }
            Divider()
            footer(logs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .onAppear { restoreColumns() }
        .onChange(of: formatRaw) { _, _ in
            if columnsData.isEmpty { columns = format == .compact ? LogcatColumn.compactDefaults : LogcatColumn.standardDefaults }
        }
        .sheet(isPresented: $showRulesEditor) {
            LogcatRulesEditor(focusRuleID: editorFocusRuleID) { search = $0; applySearch($0) }
                .environmentObject(model)
        }
        .sheet(item: $ruleDraft) { draft in
            LogcatRuleConditionView(draft: draft).environmentObject(model)
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            if model.isLogcatRunning {
                iconButton("stop.fill", help: L("Stop Logcat"), id: ControlID.logcatStop) { model.stopLogcat() }
            } else {
                iconButton("play.fill", active: model.selectedDeviceReady, help: L("Start Logcat"),
                           id: ControlID.logcatStart) { model.startLogcat() }
                    .disabled(!model.selectedDeviceReady)
            }
            iconButton("arrow.clockwise", help: L("Restart Logcat"), id: ControlID.logcatRestart) { model.restartLogcat() }
                .disabled(!model.selectedDeviceReady)
            Picker("App", selection: Binding(get: { model.selectedPackageName }, set: {
                model.choosePackage($0)
                selectedProcessName = ""
            })) {
                Text(L("All Packages / None")).tag("")
                if !model.selectedPackageName.isEmpty && !model.installedApps.contains(where: { $0.name == model.selectedPackageName }) {
                    Text(L("%@ (project config)", model.selectedPackageName)).tag(model.selectedPackageName)
                }
                ForEach(model.installedApps.filter { !debugOnly || $0.debuggable == true || $0.name == model.selectedPackageName }) { app in
                    Text(app.name + (app.debuggable == true ? "  · " + L("Debug") : (app.debuggable == nil ? "  · " + L("Unknown") : ""))).tag(app.name)
                }
            }
            .labelsHidden().frame(minWidth: 90, maxWidth: .infinity).help(model.packageMessage)
            if model.isRefreshingPackages {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 18, height: 18)
            } else {
                iconButton("arrow.clockwise", help: L("Rescan installed packages and debuggable flags on the device") + " · " + model.packageMessage,
                           id: ControlID.logcatRefreshPackages) { model.refreshPackages() }
                    .disabled(!model.selectedDeviceReady)
            }
            Menu {
                Picker(L("Minimum Level"), selection: $logLevel) {
                    ForEach(Self.levels, id: \.tag) { Text($0.title).tag($0.tag) }
                }.pickerStyle(.inline)
            } label: { Text(Self.levels.first { $0.tag == logLevel }?.short ?? logLevel) }
                .menuStyle(.borderlessButton).fixedSize().help(L("Minimum log level"))
            Menu {
                Picker(L("Process"), selection: $selectedProcessName) {
                    Text(L("All Processes")).tag("")
                    ForEach(Array(Set(model.appProcesses.map(\.name))).sorted(), id: \.self) { name in
                        Text(name == model.selectedPackageName ? L("Main Process") : name).tag(name)
                    }
                }.pickerStyle(.inline)
            } label: { Image(systemName: selectedProcessName.isEmpty ? "square.stack.3d.up" : "square.stack.3d.up.fill") }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(!onlyApp || model.appProcesses.isEmpty)
                .help(selectedProcessName.isEmpty ? L("Process: All") : L("Process: %@", selectedProcessName))
                .accessibilityLabel(selectedProcessName.isEmpty ? L("Process: All") : L("Process: %@", selectedProcessName))
            iconButton("arrow.down.to.line", active: autoScroll && frozenEntries == nil, help: L("Scroll to Bottom and Follow Latest Logs"),
                       id: ControlID.logcatFollow) {
                autoScroll = true
            }.disabled(frozenEntries != nil)
            Button(action: toggleFreeze) {
                Image(systemName: frozenEntries == nil ? "snowflake" : "play.fill")
                    .frame(width: 18, height: 18).foregroundStyle(frozenEntries == nil ? Theme.text : Theme.warning)
            }.buttonStyle(.borderless)
                .accessibilityIdentifier(ControlID.logcatFreeze)
                .accessibilityLabel(frozenEntries == nil ? L("Pause the display: logs keep arriving; filters still apply to the paused snapshot") : L("Resume: restore live updates"))
                .help(frozenEntries == nil ? L("Pause the display: logs keep arriving; filters still apply to the paused snapshot") : L("Resume: restore live updates"))
            iconButton("trash", help: L("Clear the UI buffer; does not run adb logcat -c"), id: ControlID.logcatClear) { model.clearLogs(); frozenEntries = nil }
            iconButton("doc.on.doc", help: L("Copy the filtered logs"), id: ControlID.logcatCopy) { copyLogs(visibleLogs) }
            formatMenu
            Menu {
                Toggle(L("Debuggable Only"), isOn: $debugOnly)
                Toggle(L("App Only"), isOn: $onlyApp)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(L("Debuggable Only: the app list shows only debuggable packages · App Only: show only logs from the selected app"))
                .accessibilityLabel(L("Debuggable Only: the app list shows only debuggable packages · App Only: show only logs from the selected app"))
        }
        .font(AppFont.callout).padding(.horizontal, 10).frame(height: 34)
    }

    private var formatMenu: some View {
        Menu {
            Picker(L("View Format"), selection: $formatRaw) {
                ForEach(LogcatTableFormat.allCases) { Text($0.title).tag($0.rawValue) }
            }.pickerStyle(.inline)
            Divider()
            ForEach(LogcatColumn.allCases, id: \.self) { column in
                Toggle(column.title, isOn: columnBinding(column)).disabled(column == .message)
            }
            Divider()
            Toggle(L("Soft-Wrap"), isOn: $softWrap)
            Divider()
            Menu(L("Font Size (%@)", Int(fontSize))) {
                Button(L("Increase Font Size")) { storedFontSize = fontSize + 1 }
                    .disabled(fontSize >= LogcatPreferences.fontSizeRange.upperBound)
                Button(L("Decrease Font Size")) { storedFontSize = fontSize - 1 }
                    .disabled(fontSize <= LogcatPreferences.fontSizeRange.lowerBound)
                Button(L("Default Font Size (%@)", Int(LogcatPreferences.defaultFontSize))) {
                    storedFontSize = LogcatPreferences.defaultFontSize
                }.disabled(fontSize == LogcatPreferences.defaultFontSize)
            }
            Divider()
            Picker(L("Buffer Capacity"), selection: $model.logcatBufferLimit) {
                Text("2,000").tag(2_000)
                Text("10,000").tag(10_000)
                Text("50,000").tag(50_000)
            }
            Divider()
            Button(L("Export Filtered Logs…")) { exportLogs(visibleLogs) }
        } label: { Image(systemName: "tablecells") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(L("Format, columns, font size, Soft-Wrap, buffer capacity, and export"))
            .accessibilityLabel(L("Format, columns, font size, Soft-Wrap, buffer capacity, and export"))
    }

    private func searchRow(_ suggestions: @escaping (LogcatCompletionToken) -> [String]) -> some View {
        HStack(spacing: 6) {
            baseRulesMenu
            Button { showHistory.toggle() } label: { Image(systemName: "clock.arrow.circlepath") }
                .buttonStyle(.borderless).help(L("Query History and Favorites"))
                .accessibilityLabel(L("Query History and Favorites"))
                .popover(isPresented: $showHistory, arrowEdge: .bottom) { historyPopover }
            Button {
                showHistory = false
                showQueryHelp = false
                queryFocusRequest &+= 1
            } label: { Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText) }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .help(L("Focus Logcat Search (⌘F)"))
                .accessibilityLabel(L("Focus Logcat Search (⌘F)"))
            LogcatQueryEditor(text: Binding(get: { search }, set: { search = $0; applySearch($0) }),
                              placeholder: L("Search text, or tag:  tag~:regex  -message:  level:W  package:mine  is:crash"),
                              suggestionProvider: suggestions, onSubmit: submitSearch,
                              focusRequest: queryFocusRequest)
                .frame(height: 23)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(queryInput.isError ? Theme.danger : (queryInput.isIncomplete ? Theme.warning : Color.clear), lineWidth: 1.5))
            if !search.isEmpty {
                Button { search = ""; query = .empty; queryInput = .valid } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).help(L("Clear search"))
                    .accessibilityLabel(L("Clear search"))
            }
            Button { showQueryHelp.toggle() } label: { Image(systemName: "questionmark.circle") }
                .buttonStyle(.borderless).help(L("Filter syntax (compatible with Android Studio Logcat)"))
                .accessibilityLabel(L("Filter syntax (compatible with Android Studio Logcat)"))
                .popover(isPresented: $showQueryHelp, arrowEdge: .bottom) { queryHelp }
        }
        .padding(.horizontal, 10).padding(.bottom, 7)
    }

    @ViewBuilder private var inlineStatus: some View {
        if model.logcatRules.isEnabled && !model.compiledLogcatRules.activeNames.isEmpty {
            Button { editorFocusRuleID = nil; showRulesEditor = true } label: {
                Label(L("%@ Base Rules active: %@", model.compiledLogcatRules.activeNames.count,
                        model.compiledLogcatRules.activeNames.joined(separator: " · ")), systemImage: "line.3.horizontal.decrease.circle")
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).font(AppFont.caption).foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 10).padding(.bottom, 5)
                .help(L("Click to manage Base Rules; they are combined (AND) with the search field conditions"))
        }
        if let message = queryInput.message {
            Label(L("%@ (still using the last valid filter)", message),
                  systemImage: queryInput.isError ? "exclamationmark.triangle" : "ellipsis.circle")
                .font(AppFont.caption).foregroundStyle(queryInput.isError ? Theme.danger : Theme.warning)
                .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.bottom, 5)
        }
        if onlyApp && !model.selectedPackageName.isEmpty && model.appProcesses.isEmpty {
            Text(L("The target app has no recognizable running process; the view will not fall back to all logs. Its processes (UID / PID) are tracked automatically once the app starts."))
                .font(AppFont.caption).foregroundStyle(Theme.warning).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.bottom, 5)
        }
    }

    private var historyPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Query History and Favorites")).font(AppFont.headline).padding(10)
            Divider()
            if history.sortedItems.isEmpty {
                Text(L("No query history yet")).foregroundStyle(Theme.secondaryText).padding(20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(history.sortedItems) { item in
                            HStack(spacing: 6) {
                                Button { selectHistory(item) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).lineLimit(1)
                                        if !item.name.isEmpty { Text(item.query).font(AppFont.caption).foregroundStyle(Theme.secondaryText).lineLimit(1) }
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button { history.toggleFavorite(item.id) } label: {
                                    Image(systemName: item.isFavorite ? "star.fill" : "star").foregroundStyle(item.isFavorite ? Theme.warning : Theme.secondaryText)
                                }.buttonStyle(.borderless).help(L("Favorite")).accessibilityLabel(L("Favorite"))
                                Button { history.delete(item.id) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).help(L("Delete")).accessibilityLabel(L("Delete"))
                            }.padding(.horizontal, 10).padding(.vertical, 7)
                            Divider()
                        }
                    }
                }.frame(maxHeight: 330)
            }
        }.frame(width: 460).frame(minHeight: 80)
    }

    private var baseRulesMenu: some View {
        let compiled = model.compiledLogcatRules
        return Menu {
            Toggle(L("Enable Base Rules"), isOn: $model.logcatRules.isEnabled)
            Divider()
            if model.logcatRules.rules.isEmpty { Text(L("No saved rules")) }
            ForEach($model.logcatRules.rules) { $rule in
                Toggle(rule.displayName + (compiled.errors[rule.id] == nil ? "" : "  ⚠︎ " + L("Invalid")), isOn: $rule.isEnabled)
            }
            Divider()
            Button(L("Save Current Search as Base Rule")) { saveSearchAsRule() }
                .disabled(search.trimmingCharacters(in: .whitespaces).isEmpty || queryInput.message != nil)
            Button(L("Manage Base Rules…")) { editorFocusRuleID = nil; showRulesEditor = true }
        } label: { Image(systemName: compiled.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(compiled.isEmpty ? L("Base Rules: not active") : L("Base Rules active: %@", compiled.activeNames.joined(separator: " · ")))
            .accessibilityLabel(compiled.isEmpty ? L("Base Rules: not active") : L("Base Rules active: %@", compiled.activeNames.joined(separator: " · ")))
    }

    private var queryHelp: some View {
        let rows: [(String, String)] = [
            ("timeout", L("Line contains (case-insensitive); \"a b\" matches a phrase with spaces")),
            ("~:GET\\s+/api", L("Line regex")), ("tag:OkHttp", L("Tag contains")),
            ("tag=:OkHttp", L("Tag equals exactly (case-sensitive)")), ("tag~:^(Ok|Retro)", L("Tag regex (case-insensitive by default; (?-i) turns that off)")),
            ("message:  message~:", L("Message contains / regex")), ("-tag:chatty", L("Prefix any condition with - to exclude")),
            ("level:W", L("Minimum level V/D/I/W/E/F")), ("package:mine", L("The selected app; package:xxx matches package names containing xxx")),
            ("process:  pid:1234", L("Process name / PID")), ("age:5m", L("Last 5 minutes (s/m/h/d, by log timestamp)")),
            ("is:crash  is:stacktrace", L("Crash logs / stack trace lines")), ("name:Network", L("History display name only; the last name: value wins")),
            ("tag:A tag:B level:E", L("Same key is OR, different keys are AND")), ("(tag:A | tag:B) & -message:x", L("Explicit | & and parentheses")),
            (L("Base Rules (funnel on the left)"), L("Saved common rules; checked ones are combined with each other, then with this search"))
        ]
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("Logcat Filter Syntax")).font(AppFont.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                ForEach(rows, id: \.0) { row in GridRow { Text(row.0).font(AppFont.mono).foregroundStyle(Theme.accent).textSelection(.enabled); Text(row.1).font(AppFont.callout).foregroundStyle(Theme.secondaryText) } }
            }
        }.padding(14)
    }

    /// Same layout as the Changes clean state. Only paused views get it: a live
    /// stream fills in by itself, while a paused one stays empty until acted on.
    @ViewBuilder private var pausedEmptyState: some View {
        if frozenEntries != nil || !model.isLogcatRunning {
            VStack(spacing: 10) {
                Image(systemName: frozenEntries != nil ? "snowflake" : "pause.circle")
                    .font(.system(size: 26)).foregroundStyle(Theme.accent)
                Text(frozenEntries != nil ? L("No logs in the paused snapshot") : L("Logcat is paused"))
                    .font(.headline)
                Text(frozenEntries != nil
                     ? L("Logs keep arriving in the background. Resume to show the latest.")
                     : L("Logs appear here once a device is connected and Logcat is live."))
                    .font(AppFont.caption).foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                if frozenEntries != nil {
                    Button(L("Resume")) { toggleFreeze() }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func footer(_ logs: [LogcatEntry]) -> some View {
        HStack {
            if let frozenEntries {
                Text(L("Paused · %@ in snapshot · showing %@ · %@ new since pause", frozenEntries.count, logs.count,
                       max(0, model.receivedLogLines - frozenAtLineCount))).foregroundStyle(Theme.warning)
            } else {
                Text(L("Buffer %@/%@ · showing %@", model.logEntries.count, model.logcatBufferLimit, logs.count)
                     + (model.droppedLogLines > 0 ? " · " + L("Dropped (high volume): %@", model.droppedLogLines) : ""))
            }
            Spacer(minLength: 6)
            Text(!model.selectedDeviceReady && !model.selectedSerial.isEmpty ? "○ " + L("Disconnected") : (model.isLogcatRunning ? "● " + L("Live") : "○ " + L("Paused")))
                .foregroundStyle(model.isLogcatRunning ? Theme.success : Theme.secondaryText)
        }.lineLimit(1).font(AppFont.caption).foregroundStyle(Theme.secondaryText).padding(.horizontal, 10).padding(.vertical, 5)
    }

    /// Suggests values from the rows currently on screen (frequency first) and
    /// falls back to the device-wide recent vocabulary when the visible window
    /// has none. Building runs only when AppKit asks for completions.
    private func completionProvider(for entries: [LogcatEntry]) -> (LogcatCompletionToken) -> [String] {
        let sample = Array(entries.suffix(500))
        let historyItems = history.sortedItems
        let recent = model.logcatCompletionVocabulary
        let installedPackages = model.logcatCompletionPackages
        let deviceProcesses = model.logcatCompletionProcesses
        return { token in
            var vocabulary = LogcatCompletionVocabulary.build(from: sample)
            if vocabulary.tags.isEmpty { vocabulary.tags = recent.tags }
            if vocabulary.packages.isEmpty { vocabulary.packages = recent.packages }
            if vocabulary.processes.isEmpty { vocabulary.processes = recent.processes }
            if vocabulary.pids.isEmpty { vocabulary.pids = recent.pids }
            vocabulary.appendMissing(packages: installedPackages, processes: deviceProcesses)
            vocabulary.history = historyItems.map(\.query)
            vocabulary.names = historyItems.map(\.name).filter { !$0.isEmpty }
            return LogcatCompletion.candidates(for: token, vocabulary: vocabulary)
        }
    }

    private func applySearch(_ text: String) {
        switch LogcatQuery.parseState(text) {
        case .valid(let parsed):
            query = parsed
            queryInput = .valid
        case .incomplete(let error):
            queryInput = .incomplete(error.message)
        case .error(let error):
            queryInput = .error(error.message)
        }
    }

    private func submitSearch() {
        guard queryInput.message == nil, !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        history.record(search, name: query.displayName ?? "")
    }

    private func selectHistory(_ item: LogcatHistoryItem) {
        search = item.query
        applySearch(item.query)
        history.record(item.query, name: item.name)
        showHistory = false
    }

    private func saveSearchAsRule() {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, queryInput.message == nil else { return }
        editorFocusRuleID = model.addLogcatRule(name: query.displayName ?? String(text.prefix(30)), query: text, enabled: true)
        model.logcatRules.isEnabled = true
        search = ""; query = .empty; queryInput = .valid
        showRulesEditor = true
    }

    private func toggleFreeze() {
        if frozenEntries == nil {
            frozenEntries = model.logEntries
            frozenAtLineCount = model.receivedLogLines
        } else {
            frozenEntries = nil
        }
    }

    private func addQueryCondition(_ condition: String) {
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        search = trimmed.isEmpty ? condition : "(\(trimmed)) & \(condition)"
        applySearch(search)
    }

    private func columnBinding(_ column: LogcatColumn) -> Binding<Bool> {
        Binding(get: { columns.contains(column) }, set: { enabled in
            if enabled { columns.insert(column) } else { columns.remove(column) }
            columnsData = (try? JSONEncoder().encode(columns.map(\.rawValue).sorted())) ?? Data()
        })
    }

    private func restoreColumns() {
        guard !columnsData.isEmpty, let raw = try? JSONDecoder().decode([String].self, from: columnsData) else {
            columns = format == .compact ? LogcatColumn.compactDefaults : LogcatColumn.standardDefaults
            return
        }
        columns = Set(raw.compactMap(LogcatColumn.init(rawValue:)))
        if !columns.contains(.message) { columns.insert(.message) }
    }

    private func iconButton(_ symbol: String, active: Bool = false, help: String, id: String? = nil,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 18, height: 18).foregroundStyle(active ? Theme.accent : Theme.text) }
            .buttonStyle(.borderless).semanticControl(id, role: .button, label: help).help(help).accessibilityLabel(help)
    }

    private func copyLogs(_ logs: [LogcatEntry]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(logs.map(\.raw).joined(separator: "\n"), forType: .string)
    }

    private func exportLogs(_ logs: [LogcatEntry]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "logcat.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? Data(logs.map(\.raw).joined(separator: "\n").utf8).write(to: url)
    }
}
#endif
