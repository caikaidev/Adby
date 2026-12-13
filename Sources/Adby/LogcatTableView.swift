#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

enum LogcatTableFormat: String, Codable, CaseIterable, Identifiable {
    case standard, compact
    var id: String { rawValue }
    var title: String { self == .standard ? L("Standard") : L("Compact") }
}

enum LogcatColumn: String, Codable, CaseIterable, Hashable {
    case date, process, tag, package, level, message

    var title: String {
        switch self {
        case .date: return L("Date / Time")
        case .process: return L("PID / TID")
        case .tag: return L("Tag")
        case .package: return L("Package")
        case .level: return L("Level")
        case .message: return L("Message")
        }
    }

    static var standardDefaults: Set<LogcatColumn> { Set(allCases) }
    static var compactDefaults: Set<LogcatColumn> { [.date, .tag, .level, .message] }
}

private enum LogcatRowAction {
    case draft, locate
    case copyRow, copyMessage, copyAll, copySelectedMessages, copySelectedTags
    case includeTag, excludeTag, includePackage, excludePackage, includePID, excludePID
}

private final class LogcatEntryBox: NSObject {
    let entry: LogcatEntry
    let action: LogcatRowAction
    init(_ entry: LogcatEntry, action: LogcatRowAction) {
        self.entry = entry
        self.action = action
    }
}

private final class LogcatScrollView: NSScrollView {
    var onScrollUp: () -> Void = {}
    var onLayout: () -> Void = {}
    override func layout() {
        super.layout()
        onLayout()
    }
    override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaY > 0 || event.deltaY > 0 { onScrollUp() }
        super.scrollWheel(with: event)
    }
}

final class LogcatNativeTableView: NSTableView {
    var menuBuilder: (NSEvent) -> NSMenu? = { _ in nil }
    var copySelection: () -> Void = {}
    var onRowMouseDown: () -> Void = {}

    override func mouseDown(with event: NSEvent) {
        onRowMouseDown()
        super.mouseDown(with: event)
    }

    @objc func copy(_ sender: Any?) { copySelection() }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if responder is LogcatSelectableTextView { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuBuilder(event) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "c" {
            copySelection()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class LogcatRowView: NSTableRowView {
    var isSystemEvent = false
    override func drawBackground(in dirtyRect: NSRect) {
        if isSystemEvent {
            Theme.NS.warning.withAlphaComponent(0.09).setFill()
            dirtyRect.fill()
        } else {
            super.drawBackground(in: dirtyRect)
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        Theme.NS.selection.setFill()
        dirtyRect.fill()
    }
}

/// View-based NSTableView: row views are reused and only visible rows exist.
struct LogcatTableView: NSViewRepresentable {
    let entries: [LogcatEntry]
    let highlight: LogcatQuery
    let format: LogcatTableFormat
    let columns: Set<LogcatColumn>
    let softWrap: Bool
    let fontSize: Double
    let follow: Bool
    let onFollowChange: (Bool) -> Void
    let onQuery: (String) -> Void
    var onRule: (LogcatRuleDraft) -> Void = { _ in }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var entries: [LogcatEntry] = []
        var entryIDs: [UUID] = []
        var highlight = LogcatQuery.empty
        var highlightSource = ""
        var format: LogcatTableFormat = .standard
        var columns = LogcatColumn.standardDefaults
        var softWrap = false
        var follow = true
        var onFollowChange: (Bool) -> Void = { _ in }
        var onQuery: (String) -> Void = { _ in }
        var onRule: (LogcatRuleDraft) -> Void = { _ in }
        var textSelection: LogcatTextSelection?
        var isSelectingText = false
        var pendingUpdate: (() -> Void)?
        weak var table: NSTableView?
        fileprivate var heightCache: [UUID: CGFloat] = [:]
        private var cachedMessageWidth: CGFloat = -1
        private var isFittingColumns = false
        fileprivate var suppressSelection = false
        fileprivate var isProgrammaticScroll = false
        private var boundsObserver: NSObjectProtocol?
        private(set) var fontSize = LogcatPreferences.defaultFontSize
        private var font = NSFont.monospacedSystemFont(ofSize: LogcatPreferences.defaultFontSize, weight: .regular)
        private var boldFont = NSFont.monospacedSystemFont(ofSize: LogcatPreferences.defaultFontSize, weight: .semibold)
        var singleLineHeight: CGFloat {
            ceil(max(font.ascender - font.descender + font.leading,
                     boldFont.ascender - boldFont.descender + boldFont.leading)) + 8
        }

        @discardableResult
        func setFontSize(_ value: Double) -> Bool {
            let size = LogcatPreferences.normalizedFontSize(value)
            guard size != fontSize else { return false }
            fontSize = size
            font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            boldFont = NSFont.monospacedSystemFont(ofSize: size, weight: .semibold)
            heightCache.removeAll()
            return true
        }
        private lazy var dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            return formatter
        }()

        func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, entries.indices.contains(row) else { return nil }
            let entry = entries[row]
            let column = LogcatColumn(rawValue: tableColumn.identifier.rawValue) ?? .message
            let identifier = NSUserInterfaceItemIdentifier("cell-\(column.rawValue)")
            if column == .tag || column == .message {
                let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? LogcatSelectableTextView)
                    ?? LogcatSelectableTextView(frame: .zero)
                cell.identifier = identifier
                configureSelectable(cell, entry: entry, column: column)
                return cell
            }
            let cell: NSTextField
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTextField {
                cell = reused
            } else {
                cell = NSTextField(labelWithString: "")
                cell.identifier = identifier
                cell.font = font
                cell.isBordered = false
                cell.isEditable = false
                cell.isSelectable = false
                cell.drawsBackground = false
                cell.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            configure(cell, entry: entry, column: column)
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let view = LogcatRowView()
            view.isSystemEvent = entries.indices.contains(row) && entries[row].systemEventKind != nil
            return view
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard softWrap, entries.indices.contains(row), columns.contains(.message) else { return singleLineHeight }
            let entry = entries[row]
            let width = tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(LogcatColumn.message.rawValue))?.width ?? 400
            if cachedMessageWidth != width { heightCache.removeAll(); cachedMessageWidth = width }
            if let cached = heightCache[entry.id] { return cached }
            let textWidth = max(20, width - 14)
            let bounds = (entry.message as NSString).boundingRect(
                with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: entry.systemEventKind == nil ? font : boldFont])
            let height = max(singleLineHeight, ceil(bounds.height) + 8)
            heightCache[entry.id] = height
            return height
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard !isFittingColumns else { return }
            if let table, let scroll = table.enclosingScrollView {
                fitWrappedMessage(in: table, scroll: scroll)
            }
            heightCache.removeAll()
            table?.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count))
        }

        func fitWrappedMessage(in table: NSTableView, scroll: NSScrollView) {
            guard softWrap, !isFittingColumns,
                  let message = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(LogcatColumn.message.rawValue)) else { return }
            let metadataWidth = table.tableColumns.filter { $0 !== message }.reduce(CGFloat.zero) { $0 + $1.width }
            let spacing = CGFloat(table.numberOfColumns) * table.intercellSpacing.width
            let width = max(120, scroll.contentSize.width - metadataWidth - spacing)
            guard abs(message.width - width) > 0.5 else { return }
            isFittingColumns = true
            defer { isFittingColumns = false }
            message.width = width
            table.setFrameSize(NSSize(width: metadataWidth + spacing + width, height: table.frame.height))
            heightCache.removeAll()
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count))
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            if !suppressSelection {
                clearTextSelection()
                onFollowChange(false)
            }
        }

        func clearTextSelection() {
            textSelection = nil
            table?.enumerateAvailableRowViews { row, _ in
                for cell in row.subviews.compactMap({ $0 as? LogcatSelectableTextView }) {
                    cell.configuring = true
                    cell.setSelectedRange(NSRange(location: 0, length: 0))
                    cell.configuring = false
                }
            }
        }

        func reconcileTextSelection() {
            if let selection = textSelection, selection.text(in: entries) == nil {
                clearTextSelection()
            }
        }

        func captureSelection(_ cell: LogcatSelectableTextView) {
            guard let id = cell.entryID else { return }
            let selection = LogcatTextSelection(entryID: id, field: cell.field, range: cell.selectedRange())
            // Ignore stale callbacks from cells detached during reload/reuse.
            guard let entry = entries.first(where: { $0.id == id }),
                  cell.string == (cell.field == .tag ? entry.tag ?? "" : entry.message) else { return }
            textSelection = selection.text(in: entries) == nil ? nil : selection
            if textSelection != nil { onFollowChange(false) }
        }

        func configureSelectable(_ cell: LogcatSelectableTextView, entry: LogcatEntry, column: LogcatColumn) {
            let label = NSTextField(labelWithString: "")
            configure(label, entry: entry, column: column)
            cell.configuring = true
            cell.entryID = entry.id
            cell.field = column == .tag ? .tag : .message
            cell.font = label.font
            cell.textStorage?.setAttributedString(label.attributedStringValue)
            cell.toolTip = entry.raw
            cell.textContainer?.widthTracksTextView = true
            cell.textContainer?.maximumNumberOfLines = softWrap && column == .message ? 0 : 1
            cell.textContainer?.lineBreakMode = softWrap && column == .message ? .byWordWrapping : .byClipping
            let selection = textSelection
            cell.setSelectedRange(selection?.entryID == entry.id && selection?.field == cell.field
                                  ? selection!.range : NSRange(location: 0, length: 0))
            cell.configuring = false
            cell.onSelection = { [weak self] in self?.captureSelection($0) }
            cell.onBeginSelection = { [weak self, weak cell] _ in
                guard let self, let cell, let table = self.table,
                      let row = self.entries.firstIndex(where: { $0.id == cell.entryID }) else { return }
                self.isSelectingText = true
                self.clearTextSelection()
                self.onFollowChange(false)
                self.suppressSelection = true
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                self.suppressSelection = false
            }
            cell.onEndSelection = { [weak self] in
                guard let self else { return }
                self.isSelectingText = false
                let update = self.pendingUpdate
                self.pendingUpdate = nil
                update?()
            }
            cell.onRowMouseDown = { [weak self] event in self?.table?.mouseDown(with: event) }
            cell.menuBuilder = { [weak self] in self?.menu(for: $0) }
            cell.copySelection = { [weak self] in self?.copySelectedRows() }
        }

        func observeBounds(of clipView: NSClipView, table: NSTableView) {
            clipView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                                    object: clipView, queue: .main) { [weak self] _ in
                guard let self, self.follow, !self.isProgrammaticScroll else { return }
                let bottom = max(0, table.frame.height - clipView.bounds.height)
                if clipView.bounds.origin.y < bottom - 2 { self.onFollowChange(false) }
            }
        }

        func withProgrammaticScroll(_ updates: () -> Void) {
            let previous = isProgrammaticScroll
            isProgrammaticScroll = true
            updates()
            isProgrammaticScroll = previous
        }

        deinit {
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        }

        private func sourceName(_ message: String) -> String? {
            guard let range = message.range(of: #"[^\s():/]+\.(kt|java)(?=:\d+\))"#, options: .regularExpression) else { return nil }
            return String(message[range])
        }

        @objc func performRowAction(_ item: NSMenuItem) {
            guard let box = item.representedObject as? LogcatEntryBox else { return }
            let entry = box.entry
            switch box.action {
            case .draft:
                let lines = table?.selectedRowIndexes.prefix(200).compactMap {
                    entries.indices.contains($0) ? entries[$0].raw : nil
                } ?? [entry.raw]
                NotificationCenter.default.post(name: .adbyDraft, object: "Logcat\n" + String(lines.joined(separator: "\n").prefix(32000)))
            case .locate:
                if let name = sourceName(entry.message) { NotificationCenter.default.post(name: .adbyLocate, object: name) }
            case .copyRow: copy([entry.raw])
            case .copyMessage: copy([entry.message])
            case .copyAll: copy(entries.map(\.raw))
            case .copySelectedMessages: copy(selectedValues(column: .message))
            case .copySelectedTags: copy(selectedValues(column: .tag))
            case .includeTag:
                if let value = entry.tag { onQuery("tag=:\(quoted(value))") }
            case .excludeTag:
                if let value = entry.tag { onQuery("-tag=:\(quoted(value))") }
            case .includePackage:
                if let value = entry.associatedPackage { onQuery("package=:\(quoted(value))") }
            case .excludePackage:
                if let value = entry.associatedPackage { onQuery("-package=:\(quoted(value))") }
            case .includePID:
                if let value = entry.pid { onQuery("pid:\(value)") }
            case .excludePID:
                if let value = entry.pid { onQuery("-pid:\(value)") }
            }
        }

        func menu(for event: NSEvent) -> NSMenu? {
            guard let table else { return nil }
            let point = table.convert(event.locationInWindow, from: nil)
            let row = table.row(at: point)
            let columnIndex = table.column(at: point)
            let column = table.tableColumns.indices.contains(columnIndex)
                ? LogcatColumn(rawValue: table.tableColumns[columnIndex].identifier.rawValue) : nil
            let menu = NSMenu()
            if entries.indices.contains(row) {
                suppressSelection = true
                if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
                suppressSelection = false
                let entry = entries[row]
                addSelectionActions(to: menu, entry: entry, column: column)
                add(menu, L("Add to Agent"), .draft, entry)
                if let name = sourceName(entry.message) { add(menu, L("Search for %@", name), .locate, entry) }
                menu.addItem(.separator())
                add(menu, L("Copy Row"), .copyRow, entry)
                add(menu, L("Copy Message"), .copyMessage, entry)
                add(menu, L("Copy Selected Rows’ Messages"), .copySelectedMessages, entry)
                add(menu, L("Copy Selected Rows’ Tags"), .copySelectedTags, entry)
                add(menu, L("Copy All Filtered Results"), .copyAll, entry)
                menu.addItem(.separator())
                if entry.tag != nil {
                    add(menu, L("Add Tag to Query"), .includeTag, entry)
                    add(menu, L("Exclude Tag in Query"), .excludeTag, entry)
                }
                if entry.associatedPackage != nil {
                    add(menu, L("Add Package to Query"), .includePackage, entry)
                    add(menu, L("Exclude Package in Query"), .excludePackage, entry)
                }
                if entry.pid != nil {
                    add(menu, L("Add PID to Query"), .includePID, entry)
                    add(menu, L("Exclude PID in Query"), .excludePID, entry)
                }
            }
            return menu.items.isEmpty ? nil : menu
        }

        func copySelectedRows() {
            if let text = textSelection?.text(in: entries) { copy([text]); return }
            let selected = table?.selectedRowIndexes.compactMap { entries.indices.contains($0) ? entries[$0].raw : nil } ?? []
            copy(selected)
        }

        func selectedValues(column: LogcatColumn) -> [String] {
            table?.selectedRowIndexes.compactMap { row in
                guard entries.indices.contains(row) else { return nil }
                switch column {
                case .message: return entries[row].message
                case .tag: return entries[row].tag ?? ""
                default: return entries[row].raw
                }
            } ?? []
        }

        func addSelectionActions(to menu: NSMenu, entry: LogcatEntry, column: LogcatColumn?) {
            guard let selection = textSelection, selection.entryID == entry.id,
                  column?.rawValue == selection.field.rawValue,
                  let text = selection.text(in: entries) else { return }
            let copyItem = NSMenuItem(title: L("Copy Selected Text"), action: #selector(copyText(_:)), keyEquivalent: "")
            copyItem.target = self
            copyItem.representedObject = text
            menu.addItem(copyItem)
            for append in [true, false] {
                let item = NSMenuItem(title: L(append ? "Add to Existing Base Rule…" : "New Base Rule…"),
                                      action: #selector(createRule(_:)), keyEquivalent: "")
                item.target = self
                let completeTag = selection.field == .tag && selection.range == NSRange(location: 0, length: ((entry.tag ?? "") as NSString).length)
                item.representedObject = LogcatRuleDraft(
                    condition: .init(field: selection.field, operation: completeTag ? .equals : .contains, value: text),
                    append: append, name: L("Selected Log Text"))
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        @objc private func copyText(_ item: NSMenuItem) {
            if let text = item.representedObject as? String { copy([text]) }
        }

        @objc private func createRule(_ item: NSMenuItem) {
            if let draft = item.representedObject as? LogcatRuleDraft { onRule(draft) }
        }

        func updateColumns(in table: NSTableView) {
            let desired = LogcatColumn.allCases.filter { columns.contains($0) }
            let existing = table.tableColumns.compactMap { LogcatColumn(rawValue: $0.identifier.rawValue) }
            if existing != desired {
                for column in table.tableColumns { table.removeTableColumn(column) }
                for kind in desired {
                    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(kind.rawValue))
                    column.headerCell.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
                    table.addTableColumn(column)
                }
            }
            updateColumnTitles(in: table)
            // Format/wrap changes do not necessarily change column identities, but
            // they still need to update widths and autoresizing behavior.
            for column in table.tableColumns {
                guard let kind = LogcatColumn(rawValue: column.identifier.rawValue) else { continue }
                switch kind {
                case .date: column.width = format == .standard ? 148 : 96
                case .process: column.width = 105
                case .tag: column.width = 150
                case .package: column.width = 185
                case .level: column.width = 52
                case .message: column.width = softWrap ? 520 : 1_200
                }
                if kind == .level {
                    column.minWidth = 44; column.maxWidth = 80
                } else if kind != .message {
                    column.minWidth = 55
                }
                column.resizingMask = .userResizingMask
            }
            table.columnAutoresizingStyle = .noColumnAutoresizing
            heightCache.removeAll()
        }

        func updateColumnTitles(in table: NSTableView) {
            for column in table.tableColumns {
                guard let kind = LogcatColumn(rawValue: column.identifier.rawValue) else { continue }
                if column.title != kind.title { column.title = kind.title }
            }
        }

        private func add(_ menu: NSMenu, _ title: String, _ action: LogcatRowAction, _ entry: LogcatEntry) {
            let item = NSMenuItem(title: title, action: #selector(performRowAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = LogcatEntryBox(entry, action: action)
            menu.addItem(item)
        }

        private func quoted(_ value: String) -> String {
            guard value.contains(where: { $0.isWhitespace || $0 == "\"" }) else { return value }
            return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }

        private func copy(_ lines: [String]) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        }

        private func configure(_ cell: NSTextField, entry: LogcatEntry, column: LogcatColumn) {
            cell.font = entry.systemEventKind != nil ? boldFont : font
            cell.maximumNumberOfLines = softWrap && column == .message ? 0 : 1
            cell.lineBreakMode = softWrap && column == .message ? .byWordWrapping : .byClipping
            cell.cell?.wraps = softWrap && column == .message
            cell.toolTip = entry.raw
            let value: String
            switch column {
            case .date:
                dateFormatter.dateFormat = format == .standard ? "yyyy-MM-dd HH:mm:ss.SSS" : "HH:mm:ss.SSS"
                value = entry.deviceTimestamp.map(dateFormatter.string) ?? ""
            case .process:
                value = [entry.pid, entry.tid].compactMap { $0 }.map(String.init).joined(separator: " / ")
            case .tag: value = entry.tag ?? ""
            case .package: value = entry.associatedPackage ?? entry.processName ?? ""
            case .level: value = entry.level ?? (entry.systemEventKind == nil ? "" : "SYS")
            case .message: value = entry.message
            }
            let attributed = NSMutableAttributedString(string: value, attributes: [
                .font: cell.font ?? font,
                .foregroundColor: color(for: entry, column: column)
            ])
            let fullRange = NSRange(location: 0, length: (value as NSString).length)
            if !highlight.isEmpty, column == .tag || column == .message {
                let scope = column == .tag ? entry.tagRange : entry.messageRange
                if let scope {
                    let rawOffset = scope.location
                    for range in highlight.highlightRanges(in: entry) {
                        let intersection = NSIntersectionRange(range, scope)
                        guard intersection.length > 0 else { continue }
                        let local = NSRange(location: intersection.location - rawOffset, length: intersection.length)
                        if local.location >= 0, NSMaxRange(local) <= fullRange.length {
                            attributed.addAttribute(.backgroundColor, value: Theme.NS.logMatch, range: local)
                        }
                    }
                }
            }
            cell.attributedStringValue = attributed
        }

        private func color(for entry: LogcatEntry, column: LogcatColumn) -> NSColor {
            if entry.systemEventKind != nil { return Theme.NS.warning }
            if column == .tag, let tag = entry.tag { return tagColor(tag) }
            switch entry.level {
            case "V": return Theme.NS.logVerbose
            case "D": return Theme.NS.logDebug
            case "I": return Theme.NS.logInfo
            case "W": return Theme.NS.logWarn
            case "E": return Theme.NS.logError
            case "F": return Theme.NS.logFatal
            default: return Theme.NS.text
            }
        }

        private func tagColor(_ tag: String) -> NSColor {
            let palette = [Theme.NS.accent, Theme.NS.logDebug, Theme.NS.logInfo,
                           Theme.NS.logWarn, Theme.NS.logFatal, Theme.NS.secondaryText]
            let hash = tag.unicodeScalars.reduce(UInt32(2_166_136_261)) { ($0 ^ $1.value) &* 16_777_619 }
            return palette[Int(hash % UInt32(palette.count))]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = LogcatScrollView()
        let table = LogcatNativeTableView()
        table.headerView = NSTableHeaderView()
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.backgroundColor = Theme.NS.surface
        table.style = .plain
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.selectionHighlightStyle = .regular
        table.rowSizeStyle = .custom
        context.coordinator.setFontSize(fontSize)
        table.rowHeight = context.coordinator.singleLineHeight
        table.intercellSpacing = NSSize(width: 8, height: 1)
        table.gridStyleMask = [.solidHorizontalGridLineMask]
        table.gridColor = Theme.NS.separator.withAlphaComponent(0.35)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = Theme.NS.surface
        scroll.drawsBackground = true
        context.coordinator.table = table
        context.coordinator.observeBounds(of: scroll.contentView, table: table)
        context.coordinator.updateColumns(in: table)
        table.menuBuilder = { [weak coordinator = context.coordinator] event in coordinator?.menu(for: event) }
        table.copySelection = { [weak coordinator = context.coordinator] in coordinator?.copySelectedRows() }
        table.onRowMouseDown = { [weak coordinator = context.coordinator] in coordinator?.clearTextSelection() }
        scroll.onScrollUp = { [weak coordinator = context.coordinator] in coordinator?.onFollowChange(false) }
        scroll.onLayout = { [weak coordinator = context.coordinator, weak table, weak scroll] in
            guard let table, let scroll else { return }
            coordinator?.fitWrappedMessage(in: table, scroll: scroll)
        }
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        update(scrollView, coordinator: context.coordinator)
    }

    func update(_ scrollView: NSScrollView, coordinator: Coordinator) {
        guard let table = scrollView.documentView as? LogcatNativeTableView else { return }
        // AppKit tracks drags in a nested run loop. Do not detach/reuse the
        // tracking cell; the next stream tick applies the latest snapshot.
        guard !coordinator.isSelectingText else {
            coordinator.pendingUpdate = { [weak scrollView, weak coordinator] in
                if let scrollView, let coordinator { self.update(scrollView, coordinator: coordinator) }
            }
            return
        }
        coordinator.onFollowChange = onFollowChange
        coordinator.onQuery = onQuery
        coordinator.onRule = onRule
        let structureChanged = coordinator.format != format || coordinator.columns != columns || coordinator.softWrap != softWrap
        let fontChanged = coordinator.setFontSize(fontSize)
        coordinator.format = format
        coordinator.columns = columns
        coordinator.softWrap = softWrap
        if let selection = coordinator.textSelection,
           !columns.contains(selection.field == .tag ? .tag : .message) {
            coordinator.clearTextSelection()
        }
        if structureChanged { coordinator.updateColumns(in: table) }
        coordinator.updateColumnTitles(in: table)
        coordinator.fitWrappedMessage(in: table, scroll: scrollView)

        let ids = entries.map(\.id)
        let dataChanged = ids != coordinator.entryIDs
        let highlightChanged = highlight.source != coordinator.highlightSource
        let followChanged = coordinator.follow != follow
        let previousEntries = coordinator.entries
        coordinator.entries = entries
        coordinator.reconcileTextSelection()
        coordinator.entryIDs = ids
        coordinator.highlight = highlight
        coordinator.highlightSource = highlight.source
        coordinator.follow = follow
        if dataChanged {
            let currentIDs = Set(ids)
            coordinator.heightCache = coordinator.heightCache.filter { currentIDs.contains($0.key) }
        }
        if dataChanged || highlightChanged || structureChanged || fontChanged {
            let oldOrigin = scrollView.contentView.bounds.origin
            let visible = scrollView.contentView.documentVisibleRect
            let anchorRow = visible.minY >= 0 && table.numberOfRows > 0 ? table.row(at: visible.origin) : -1
            let anchorOffset = anchorRow >= 0 && anchorRow < table.numberOfRows ? visible.minY - table.rect(ofRow: anchorRow).minY : 0
            var restoredAnchorRow: Int?
            if !follow, anchorRow >= 0, anchorRow < previousEntries.count {
                let rowsByID = Dictionary(uniqueKeysWithValues: entries.indices.map { (entries[$0].id, $0) })
                restoredAnchorRow = (anchorRow..<previousEntries.count).lazy.compactMap { rowsByID[previousEntries[$0].id] }.first
            }
            let selectedIDs = Set(table.selectedRowIndexes.compactMap { previousEntries.indices.contains($0) ? previousEntries[$0].id : nil })
            coordinator.suppressSelection = true
            defer { coordinator.suppressSelection = false }
            table.rowHeight = coordinator.singleLineHeight
            table.reloadData()
            if !follow, let newAnchorRow = restoredAnchorRow {
                let y = table.rect(ofRow: newAnchorRow).minY + anchorOffset
                coordinator.withProgrammaticScroll {
                    scrollView.contentView.scroll(to: NSPoint(x: oldOrigin.x, y: y))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            }
            if !selectedIDs.isEmpty {
                let selected = entries.indices.filter { selectedIDs.contains(entries[$0].id) }
                if !selected.isEmpty { table.selectRowIndexes(IndexSet(selected), byExtendingSelection: false) }
            }
            if (structureChanged || fontChanged) && softWrap {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count))
            }
        }
        if follow && (dataChanged || followChanged || structureChanged || fontChanged) {
            coordinator.withProgrammaticScroll { scrollToBottom(scrollView, table: table) }
        }
    }

    private func scrollToBottom(_ scroll: NSScrollView, table: NSTableView) {
        table.layoutSubtreeIfNeeded()
        let height = max(table.frame.height, table.fittingSize.height)
        let y = max(0, height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
#endif
