#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

@MainActor
final class SourceBrowser: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = SourceBrowser()
    @Published var query = "" { didSet { search() } }
    @Published private(set) var queryFocusRequest = 0
    @Published private(set) var results = ProjectSources.Results()
    @Published private(set) var resultsQuery = ""
    @Published private(set) var status = ""
    @Published private(set) var isSearching = false
    @Published private(set) var path = ""
    @Published private(set) var line = 1
    @Published private(set) var text = ""
    @Published private(set) var tokens: [SourceHighlight.Token] = []
    @Published private(set) var revision = UUID()
    @Published private(set) var previewStatus = ""
    private(set) var roots: [String] = []
    /// Name of the checkout the current roots belong to (branch or folder name).
    private(set) var scopeLabel = ""
    private var editor: SourceEditor?
    private(set) var window: NSWindow?
    weak var preview: NSTextView?
    private let searches = LatestWorkQueue()
    private let loads = LatestWorkQueue()
    private let external = LatestWorkQueue()
    private var searchEpoch = 0
    private var searchBatch = 0
    private var loadEpoch = 0
    private var pendingQueryFocus = false
    private(set) var isOpen = false

    /// Rows from an older query stay visible, dimmed, until the new one
    /// publishes. Avoids the empty-list flash between keystrokes.
    var areResultsStale: Bool { resultsQuery != query }
    /// The same ordering the list renders: name matches first, then content.
    var orderedHits: [ProjectSources.Hit] {
        results.hits.filter { $0.preview.isEmpty } + results.hits.filter { !$0.preview.isEmpty }
    }
    var selectedHitID: String? {
        guard !path.isEmpty else { return nil }
        return orderedHits.first { $0.path == path && ($0.preview.isEmpty || $0.line == line) }?.id
    }
    /// Moves the highlighted result without wrapping. Returns whether the key
    /// belonged to result navigation even when the selection is already at an end.
    @discardableResult
    func moveSelection(by offset: Int) -> Bool {
        guard offset == -1 || offset == 1 else { return false }
        let hits = orderedHits
        guard !hits.isEmpty else { return false }
        let index = selectedHitID.flatMap { id in hits.firstIndex { $0.id == id } }
        let target: Int
        if let index {
            target = min(max(index + offset, 0), hits.count - 1)
            guard target != index else { return true }
        } else {
            target = offset > 0 ? 0 : hits.count - 1
        }
        let hit = hits[target]
        load(path: hit.path, line: hit.line)
        return true
    }
    /// Plain arrow keys belong to the result list once the current query has
    /// finished, except while composing text or when the preview itself is focused.
    func handleArrowKey(_ event: NSEvent) -> Bool {
        guard isOpen, event.type == .keyDown, event.keyCode == 125 || event.keyCode == 126 else { return false }
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        guard !results.hits.isEmpty, !areResultsStale else { return false }
        if let textView = window?.firstResponder as? NSTextView, textView.hasMarkedText() { return false }
        if let preview, window?.firstResponder === preview { return false }
        return moveSelection(by: event.keyCode == 125 ? 1 : -1)
    }
    /// Roots can nest (an extra root inside the project), so the longest match
    /// wins and the row stays relative to the most specific folder.
    func displayPath(for path: String) -> String {
        for root in roots.sorted(by: { $0.count > $1.count }) {
            let base = root == "/" ? root : root + "/"
            if path.hasPrefix(base) { return String(path.dropFirst(base.count)) }
        }
        return path
    }

    func configure(roots: [String], scopeLabel: String = "", editor: SourceEditor? = nil) {
        self.editor = editor
        self.scopeLabel = scopeLabel
        guard self.roots != roots else { return }
        cancel()
        self.roots = roots
        path = ""; text = ""; tokens = []; previewStatus = ""; revision = UUID()
        results = .init(); resultsQuery = ""
        if isOpen { search() }
    }
    func show(inBackground: Bool = false) {
        present(inBackground: inBackground)
        guard !inBackground else { return }
        pendingQueryFocus = true
        requestQueryFocus()
    }
    /// `makeKeyAndOrderFront` runs before the hosting view has mounted the text
    /// field, and the window may not be key yet. Retry once the layout settles
    /// and again when the window actually becomes key, so typing works without
    /// a click.
    private func requestQueryFocus() {
        guard isOpen else { return }
        queryFocusRequest += 1
        DispatchQueue.main.async { [weak self] in self?.applyQueryFocus() }
        // Give the hosting view time to mount the field on a first show.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.applyQueryFocus() }
    }
    private func applyQueryFocus() {
        guard pendingQueryFocus, isOpen, let window, let field = Self.firstEditableField(in: window.contentView) else { return }
        if window.makeFirstResponder(field) { pendingQueryFocus = false }
    }
    func queryDidFocus() { pendingQueryFocus = false }
    private static func firstEditableField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for subview in view.subviews {
            if let found = firstEditableField(in: subview) { return found }
        }
        return nil
    }
    private func present(inBackground: Bool) {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = L("Source Search")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: SourceBrowserView(model: self))
            window.center()
            self.window = window
        }
        let reopening = !isOpen
        isOpen = true
        if inBackground { window?.orderBack(nil) }
        else { window?.makeKeyAndOrderFront(nil) }
        if reopening {
            search()
            if !path.isEmpty { load(path: path, line: line) }
        }
    }
    func open(path: String, line: Int = 1, inBackground: Bool = false) {
        present(inBackground: inBackground)
        load(path: path, line: line)
    }
    func windowWillClose(_ notification: Notification) {
        isOpen = false
        cancel()
        text = ""; tokens = []; revision = UUID()
    }
    func cancel() {
        searches.cancel(); loads.cancel(); external.cancel()
        searchEpoch += 1; loadEpoch += 1
        isSearching = false
    }
    func search(forceRefresh: Bool = false) {
        searches.cancel()
        searchEpoch += 1
        searchBatch = 0
        let epoch = searchEpoch
        isSearching = false
        guard isOpen else { return }
        guard !roots.isEmpty else {
            results = .init(); resultsQuery = query
            status = L("Select a project first"); return
        }
        let roots = roots, query = query
        // Keep the previous rows on screen while the new query runs. Clearing
        // here made the list flash empty on every keystroke and refocus.
        status = L("Searching…")
        isSearching = true
        searches.submit(delay: 0.25) { [weak self] cancellation in
            do {
                let files = try SourceFileManifest.shared(roots: roots).files(cancellation: cancellation, forceRefresh: forceRefresh)
                var batchNumber = 0
                let results = try ProjectSources.search(files: files, query: query, cancellation: cancellation) { batch in
                    batchNumber += 1
                    let number = batchNumber
                    Task { @MainActor in
                        guard let self, self.isOpen, self.isSearching, self.searchEpoch == epoch,
                              !cancellation.isCancelled, number > self.searchBatch else { return }
                        self.searchBatch = number
                        self.results = batch
                        self.resultsQuery = query
                        self.status = L("Searching… %@ results so far", batch.hits.count)
                    }
                }
                Task { @MainActor in
                    guard let self, self.isOpen, self.searchEpoch == epoch, !cancellation.isCancelled else { return }
                    self.isSearching = false
                    self.results = results
                    self.resultsQuery = query
                    self.status = L("%@ results · %@ files skipped", results.hits.count, results.skipped) +
                        (results.truncated ? " · " + L("Results truncated; narrow your search.") : "")
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    guard let self, self.isOpen, self.searchEpoch == epoch, !cancellation.isCancelled else { return }
                    self.status = message
                    self.isSearching = false
                }
            }
        }
    }
    func beginPane() { isOpen = true; search() }
    func previewInPane(path: String, line: Int) { load(path: path, line: line) }

    private func load(path: String, line: Int) {
        loads.cancel(); loadEpoch += 1
        let epoch = loadEpoch
        self.path = path; self.line = line; text = ""; tokens = []; revision = UUID()
        previewStatus = L("Loading…")
        loads.submit(delay: 0) { [weak self] cancellation in
            do {
                let text = try ProjectSources.load(path, cancellation: cancellation)
                var lineCount = 0
                for part in text.split(separator: "\n", omittingEmptySubsequences: false) {
                    try ProjectSources.check(cancellation)
                    lineCount += 1
                    guard lineCount <= 20_000, part.utf16.count <= 16_384 else {
                        throw ProjectSources.Failure(L("Preview has too many lines or an oversized line. Open externally."))
                    }
                }
                let tokens = try SourceHighlight.tokens(text, extension: URL(fileURLWithPath: path).pathExtension,
                                                        cancellation: cancellation)
                Task { @MainActor in
                    guard let self, self.isOpen, self.loadEpoch == epoch, !cancellation.isCancelled else { return }
                    self.text = text; self.tokens = tokens; self.revision = UUID()
                    self.previewStatus = text.utf8.count > SourceHighlight.maximumBytes ?
                        L("Large preview shown without syntax highlighting.") : ""
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    guard let self, self.isOpen, self.loadEpoch == epoch, !cancellation.isCancelled else { return }
                    self.previewStatus = message
                }
            }
        }
    }
    func openExternally() {
        guard !path.isEmpty else { return }
        guard let editor else {
            NSWorkspace.shared.open(URL(fileURLWithPath: path)); return
        }
        let path = path, line = line
        let epoch = loadEpoch
        external.submit(delay: 0) { [weak self] cancellation in
            guard !cancellation.isCancelled else { return }
            // User-requested external applications are handed off, not owned by
            // a search window. Closing the preview must never kill the editor.
            let process = Process()
            process.executableURL = URL(fileURLWithPath: editor.executable.hasPrefix("/") ? editor.executable : "/usr/bin/env")
            let arguments = editor.expandedArguments(path: path, line: line)
            process.arguments = editor.executable.hasPrefix("/") ? arguments : [editor.executable] + arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() }
            catch {
                Task { @MainActor in
                    guard let self, self.isOpen, self.loadEpoch == epoch, !cancellation.isCancelled else { return }
                    self.previewStatus = L("External editor failed to open the file.")
                }
            }
        }
    }
    func findInFile() {
        guard let preview else { return }
        window?.makeFirstResponder(preview)
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        preview.performFindPanelAction(item)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Refresh Git rules and the file manifest after edits in another app.
        if isOpen { search(forceRefresh: true) }
        // The window may become key after the initial focus attempt.
        if pendingQueryFocus { requestQueryFocus() }
    }
}

private struct SourceBrowserView: View {
    @ObservedObject var model: SourceBrowser
    @FocusState private var queryFocused: Bool

    private var nameHits: [ProjectSources.Hit] { model.results.hits.filter { $0.preview.isEmpty } }
    private var contentHits: [ProjectSources.Hit] { model.results.hits.filter { !$0.preview.isEmpty } }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField(L("Search project sources"), text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .focused($queryFocused)
                Button(L("Refresh")) { model.search(forceRefresh: true) }
            }
            Text(L("Searches file names (extension ignored) and content together. Name-matched files are listed once."))
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HSplitView {
                resultsList.frame(minWidth: 300, idealWidth: 420)
                VStack(alignment: .leading) {
                    Text(model.path).font(.caption).textSelection(.enabled)
                    HStack {
                        Button(L("Find in File")) { model.findInFile() }
                            .keyboardShortcut("f", modifiers: .command)
                        Button(L("Copy Path")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(model.path, forType: .string)
                        }
                        Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.path)]) }
                        Button(L("Open Externally")) { model.openExternally() }
                            .help(L("Configured editors can use {line}. Default Open does not guarantee a line number."))
                    }.disabled(model.path.isEmpty)
                    if !model.previewStatus.isEmpty { Text(model.previewStatus).foregroundStyle(.secondary) }
                    SourceTextView(text: model.text, tokens: model.tokens, line: model.line, revision: model.revision,
                                   query: model.query, onReady: { model.preview = $0 })
                }.frame(minWidth: 400)
            }
            HStack(spacing: 6) {
                if model.isSearching { ProgressView().controlSize(.small) }
                if !model.scopeLabel.isEmpty {
                    Text(model.scopeLabel)
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                        .help(L("Search scope: %@", model.scopeLabel))
                }
                Text(model.status).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: model.queryFocusRequest, initial: true) {
            if model.isOpen && model.queryFocusRequest > 0 { queryFocused = true }
        }
        .onChange(of: queryFocused) { _, focused in
            if focused { model.queryDidFocus() }
        }
        .background {
            SourceBrowserKeys(model: model).frame(width: 0, height: 0)
        }
    }

    @ViewBuilder private var resultsList: some View {
        if model.results.hits.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                Text(model.isSearching ? L("Searching…") : L("No results"))
                    .foregroundStyle(.secondary)
                if model.query.isEmpty {
                    Text(L("Type to search file names and content"))
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                List {
                    if !nameHits.isEmpty {
                        Section {
                            ForEach(nameHits) { row($0).id($0.id) }
                        } header: {
                            sectionHeader(L("File names"), count: nameHits.count)
                        }
                    }
                    if !contentHits.isEmpty {
                        Section {
                            ForEach(contentHits) { row($0).id($0.id) }
                        } header: {
                            sectionHeader(L("Content"), count: contentHits.count)
                        }
                    }
                }
                .opacity(model.areResultsStale ? 0.55 : 1)
                .onChange(of: model.selectedHitID) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func row(_ hit: ProjectSources.Hit) -> some View {
        Button { model.open(path: hit.path, line: hit.line) } label: {
            resultLabel(hit).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected(hit) ? Color.accentColor.opacity(0.16) : Color.clear)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 5) {
            Text(title)
            Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
        }.font(.caption.weight(.semibold))
    }

    private func isSelected(_ hit: ProjectSources.Hit) -> Bool {
        model.path == hit.path && (hit.preview.isEmpty || model.line == hit.line)
    }

    private func parentFolder(of path: String) -> String {
        let parent = (model.displayPath(for: path) as NSString).deletingLastPathComponent
        return parent == "." ? "" : parent
    }

    @ViewBuilder private func resultLabel(_ hit: ProjectSources.Hit) -> some View {
        let file = URL(fileURLWithPath: hit.path)
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isSelected(hit) ? Color.accentColor : Color.clear)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(highlighted(file.lastPathComponent, query: model.query))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                    if !hit.preview.isEmpty {
                        Text("\(hit.line)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer(minLength: 0)
                }
                let parent = parentFolder(of: hit.path)
                if !parent.isEmpty {
                    Text(parent)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                }
                if !hit.preview.isEmpty {
                    Text(highlighted(hit.preview, query: model.query))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.tail)
                }
            }
        }
        .padding(.vertical, 3)
        .help(hit.preview.isEmpty ? hit.path : "\(hit.path):\(hit.line)")
    }

    /// Literal, case-insensitive mark of the active query. Filename matching is
    /// case-insensitive and content matching is literal, so every content hit
    /// still contains the query verbatim.
    private func highlighted(_ text: String, query: String) -> AttributedString {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return AttributedString(text) }
        var result = AttributedString()
        var remaining = text[...]
        var matches = 0
        while matches < 50, let range = remaining.range(of: needle, options: [.caseInsensitive]) {
            result += AttributedString(String(remaining[..<range.lowerBound]))
            var match = AttributedString(String(remaining[range]))
            match.backgroundColor = Color.yellow.opacity(0.38)
            match.inlinePresentationIntent = .stronglyEmphasized
            result += match
            remaining = remaining[range.upperBound...]
            matches += 1
        }
        result += AttributedString(String(remaining))
        return result
    }
}

/// Plain arrow keys move the result selection while the query or list has
/// focus. A local monitor sees them before a focused text field moves its caret.
private struct SourceBrowserKeys: NSViewRepresentable {
    let model: SourceBrowser

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.model = model
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.model = model
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) {
        view.stop()
        view.model = nil
    }

    final class KeyView: NSView {
        weak var model: SourceBrowser?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      let model = self.model else { return event }
                return model.handleArrowKey(event) ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
#endif
