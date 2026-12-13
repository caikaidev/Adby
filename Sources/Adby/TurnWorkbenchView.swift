#if os(macOS)
import AppKit
import SwiftUI
import AdbyAgentKit
import AdbyCore

/// Turn-based reading workbench: past turns collapse into a strip, the
/// selected turn is the main reading area, and the composer stays pinned at
/// the bottom. Reading an old turn is inherently stable — the running turn
/// streams into its own scroll view, never re-laying out the one being read.
struct TurnWorkbench: View {
    @EnvironmentObject private var acp: ACPConnectionModel

    /// How the transcript is laid out: Rune's continuous stream (default) or
    /// the turn-by-turn reading workbench.
    @AppStorage("adby.acp.transcriptDisplay") private var displayModeRaw =
        ACPTranscriptDisplayMode.stream.rawValue
    static let displayModeKey = "adby.acp.transcriptDisplay"
    private var displayMode: ACPTranscriptDisplayMode {
        ACPTranscriptDisplayMode(rawValue: displayModeRaw) ?? .stream
    }

    /// Nil selection means "always the newest turn".
    @State private var selectedTurnID: UUID?
    @State private var followLatest = true
    /// The completed answer has been scrolled to once; hide the pill after.
    @State private var resultViewed = false
    @State private var scrollController = TranscriptScrollController()
    @State private var anchorKeeper = ReadingAnchorKeeper()

    private static let bottomID = "turn-workbench-bottom"

    private var turns: [ACPTurn] {
        ACPTurnBuilder.turns(from: acp.transcript, isPrompting: acp.isPrompting)
    }

    private func selectedTurn(_ allTurns: [ACPTurn]) -> ACPTurn? {
        allTurns.first { $0.id == selectedTurnID } ?? allTurns.last
    }

    var body: some View {
        let allTurns = turns
        return Group {
            if displayMode == .stream {
                streamArea(allTurns)
            } else {
                turnArea(allTurns)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Turn bookkeeping lives here, not inside the reading area: session
        // switches can briefly clear the transcript and unmount the scroll
        // view, and these resets must not be missed.
        .onChange(of: acp.sessionId) { _, _ in
            selectedTurnID = nil
            setFollowing(true)
            resultViewed = false
            anchorKeeper.clearAnchor()
        }
        .onChange(of: turns.count) { oldCount, newCount in
            // A new turn (prompt sent, retry started, history replay) selects
            // itself and follows live output again; a cleared transcript
            // resets the same way.
            guard newCount != oldCount else { return }
            guard newCount == 0 || newCount > oldCount else { return }
            selectedTurnID = nil
            setFollowing(true)
            resultViewed = false
            anchorKeeper.clearAnchor()
        }
    }

    // MARK: - Turn reading area

    private func turnArea(_ allTurns: [ACPTurn]) -> some View {
        VStack(spacing: 0) {
            if allTurns.count > 1 {
                TurnStrip(
                    turns: allTurns,
                    selectedID: selectedTurn(allTurns)?.id,
                    onSelect: {
                        selectedTurnID = $0
                        anchorKeeper.clearAnchor()
                    }
                )
                Divider()
            }
            if allTurns.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let turn = selectedTurn(allTurns) {
                readingArea(turn, allTurns: allTurns)
            }
        }
    }

    // MARK: - Stream area

    /// Rune's reading model: one continuous document — prompts as compact
    /// rows, answers as markdown, tool calls inline — always following the
    /// newest output. Simpler than the turn workbench; kept side by side so
    /// long-session reading can switch back.
    private func streamArea(_ allTurns: [ACPTurn]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if allTurns.isEmpty {
                        emptyState
                            .padding(.vertical, 32)
                    }
                    ForEach(allTurns, id: \.id) { turn in
                        streamTurn(turn)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(ScrollFollowObserver(controller: scrollController, anchorKeeper: anchorKeeper))
            }
            .overlay(alignment: .bottomTrailing) {
                if !followLatest {
                    Button {
                        setFollowing(true)
                        scrollToStreamBottom(proxy)
                    } label: {
                        Label(L("Latest"), systemImage: "arrow.down")
                    }.padding(12)
                }
            }
            .onAppear {
                scrollController.onFollowChange = { setFollowing($0) }
                scrollToStreamBottom(proxy)
            }
            .onChange(of: acp.transcript.count) { _, _ in scrollToStreamBottom(proxy) }
            .onChange(of: acp.transcript.last?.text.utf8.count) { _, _ in scrollToStreamBottom(proxy) }
        }
    }

    private func scrollToStreamBottom(_ proxy: ScrollViewProxy) {
        guard followLatest, !acp.transcript.isEmpty else { return }
        scrollController.suppressProgrammaticScroll()
        proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }

    @ViewBuilder
    private func streamTurn(_ turn: ACPTurn) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !turn.question.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "person.crop.circle")
                        .foregroundStyle(Theme.secondaryText)
                    Text(turn.question)
                        .font(AppFont.body)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(acp.transcript[turn.range]) { entry in
                switch entry.kind {
                case .assistant:
                    SplitMarkdownText(text: entry.text)
                case .thought:
                    ThoughtRow(text: entry.text)
                case .plan:
                    planCard(entry)
                case .tool:
                    // Inline like Rune's timeline: the call's own card, no
                    // aggregated section.
                    ToolCallRow(entry: entry)
                case .system:
                    Text(entry.text)
                        .font(AppFont.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                case .user:
                    EmptyView()
                }
            }
        }
        .id(turn.id)
    }

    // MARK: - Reading area

    private func readingArea(_ turn: ACPTurn, allTurns: [ACPTurn]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    turnHeader(turn)
                    turnContent(turn)
                    // Stable scroll target for bottom pinning; scrolling
                    // to the last row id fails while the row has not been
                    // materialized by the lazy stack yet.
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(ScrollFollowObserver(
                    controller: scrollController,
                    anchorKeeper: anchorKeeper
                ))
            }
            .overlay(alignment: .bottomTrailing) {
                workbenchPill(proxy, turn: turn, allTurns: allTurns)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            .animation(AdbyMotion.snappy.animation, value: followLatest)
            .onAppear {
                scrollController.onFollowChange = { following in
                    setFollowing(following)
                }
                anchorKeeper.isReading = { [weak scrollController] in
                    guard let controller = scrollController else { return false }
                    return !controller.isFollowing && !controller.isSuppressed
                }
                anchorKeeper.onProgrammaticAdjust = { [weak scrollController] in
                    scrollController?.suppressProgrammaticScroll()
                }
            }
            .onChange(of: acp.transcript.count) { _, _ in
                scrollToLatestIfFollowing(proxy)
            }
            .onChange(of: acp.transcript.last?.text.count) { _, _ in
                scrollToLatestIfFollowing(proxy)
            }
            .onChange(of: acp.isPrompting) { _, prompting in
                handlePromptingChange(prompting, proxy: proxy)
            }
        }
    }

    private func setFollowing(_ following: Bool) {
        followLatest = following
        scrollController.isFollowing = following
        if following { anchorKeeper.clearAnchor() }
    }

    private func scrollToLatestIfFollowing(_ proxy: ScrollViewProxy) {
        let allTurns = turns
        guard followLatest,
              let selected = selectedTurn(allTurns),
              selected.id == allTurns.last?.id,
              !acp.transcript.isEmpty else { return }
        scrollController.suppressProgrammaticScroll()
        // No animation: streams emit every ~50 ms, and competing animations
        // drag the viewport away from the user's scroll wheel.
        proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }

    /// A turn settles: following readers jump to the top of the final answer
    /// (reading begins there, at the answer's first line, not at the bottom);
    /// readers elsewhere keep their position and get the pill.
    private func handlePromptingChange(_ prompting: Bool, proxy: ScrollViewProxy) {
        let allTurns = turns
        if prompting {
            setFollowing(true)
            resultViewed = false
            return
        }
        guard let latest = allTurns.last,
              let selected = selectedTurn(allTurns),
              selected.id == latest.id,
              followLatest else { return }
        resultViewed = true
        setFollowing(false)
        scrollController.suppressProgrammaticScroll()
        if let answer = latest.answerEntryID {
            proxy.scrollTo(answer, anchor: .top)
        } else {
            proxy.scrollTo(Self.bottomID, anchor: .bottom)
        }
    }

    // MARK: - Pill

    private struct PillSpec {
        let label: String
        let systemImage: String
        let help: String
        let action: () -> Void
    }

    @ViewBuilder
    private func workbenchPill(
        _ proxy: ScrollViewProxy,
        turn: ACPTurn,
        allTurns: [ACPTurn]
    ) -> some View {
        if let spec = pillSpec(proxy, turn: turn, allTurns: allTurns) {
            Button(action: spec.action) {
                HStack(spacing: 6) {
                    Image(systemName: spec.systemImage)
                        .font(.system(size: 10, weight: .semibold))
                    Text(spec.label)
                }
                .font(AppFont.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Theme.accent))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            }
            .buttonStyle(.plain)
            .padding(14)
            .help(spec.help)
        }
    }

    private func pillSpec(
        _ proxy: ScrollViewProxy,
        turn: ACPTurn,
        allTurns: [ACPTurn]
    ) -> PillSpec? {
        guard !followLatest, !acp.transcript.isEmpty else { return nil }
        let isLatest = turn.id == allTurns.last?.id
        if !isLatest {
            return PillSpec(
                label: L("Back to Latest"),
                systemImage: "arrow.down.to.line",
                help: L("Return to the latest turn"),
                action: {
                    selectedTurnID = nil
                    anchorKeeper.clearAnchor()
                    if acp.isPrompting {
                        setFollowing(true)
                        resultViewed = false
                    } else {
                        setFollowing(false)
                        resultViewed = true
                        scrollController.suppressProgrammaticScroll()
                        if let answer = allTurns.last?.answerEntryID {
                            proxy.scrollTo(answer, anchor: .top)
                        } else {
                            proxy.scrollTo(Self.bottomID, anchor: .bottom)
                        }
                    }
                }
            )
        }
        if acp.isPrompting {
            return PillSpec(
                label: L("Updates"),
                systemImage: "arrow.down",
                help: L("New output continues; click to follow again"),
                action: {
                    setFollowing(true)
                    scrollToBottomNow(proxy)
                }
            )
        }
        if !resultViewed {
            return PillSpec(
                label: L("View Result"),
                systemImage: "eye",
                help: L("The result is ready; click to read it from the beginning"),
                action: {
                    resultViewed = true
                    setFollowing(false)
                    scrollController.suppressProgrammaticScroll()
                    if let answer = turn.answerEntryID {
                        proxy.scrollTo(answer, anchor: .top)
                    }
                }
            )
        }
        return nil
    }

    private func scrollToBottomNow(_ proxy: ScrollViewProxy) {
        scrollController.suppressProgrammaticScroll()
        proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }

    // MARK: - Turn body

    private func turnHeader(_ turn: ACPTurn) -> some View {
        HStack(alignment: .top, spacing: 10) {
            TurnStatusMark(status: turn.status)
            VStack(alignment: .leading, spacing: 4) {
                Text(turn.status.label)
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
                if !turn.question.isEmpty {
                    Text(turn.question)
                        .font(AppFont.body)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.accent.opacity(0.10)))
    }

    @ViewBuilder
    private func turnContent(_ turn: ACPTurn) -> some View {
        let entries = acp.transcript[turn.range]
        let toolEntries = entries.filter { $0.kind == .tool }
        if !toolEntries.isEmpty {
            ToolActivitySection(turn: turn, entries: toolEntries)
                .id(turn.id)
        }
        ForEach(entries) { entry in
            entryRow(entry)
                .id(entry.id)
                .background(RowAnchorView(entryID: entry.id, keeper: anchorKeeper))
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: ACPConnectionModel.Entry) -> some View {
        switch entry.kind {
        case .user, .tool:
            // The question is the turn header; tool calls live in the
            // activity section.
            EmptyView()
        case .assistant:
            SplitMarkdownText(text: entry.text)
        case .thought:
            ThoughtRow(text: entry.text)
        case .plan:
            planCard(entry)
        case .system:
            Text(entry.text)
                .font(AppFont.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func planCard(_ entry: ACPConnectionModel.Entry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(entry.planEntries) { item in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: planIcon(item.status))
                        .foregroundStyle(planColor(item.status))
                    Text(item.content)
                        .font(AppFont.callout)
                        .strikethrough(item.status == "completed")
                        .foregroundStyle(item.status == "completed" ? Theme.secondaryText : Theme.text)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel.opacity(0.7)))
    }

    private func planIcon(_ status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "circle.dotted"
        case "cancelled": return "xmark.circle"
        default: return "circle"
        }
    }

    private func planColor(_ status: String) -> Color {
        switch status {
        case "completed": return Theme.success
        case "in_progress": return Theme.accent
        case "cancelled": return Theme.secondaryText
        default: return Theme.secondaryText
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 26))
                .foregroundStyle(Theme.accent)
            Text(acp.displayName).font(AppFont.headline)
            Text(acp.projectPath.isEmpty
                ? L("Choose a project in the main window first.")
                : L("Ask the agent to build, install, inspect or explain this project."))
                .font(AppFont.callout)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

extension ACPTurnStatus {
    var label: String {
        switch self {
        case .running: return L("Running")
        case .completed: return L("Completed")
        case .cancelled: return L("Cancelled")
        case .failed: return L("Failed")
        }
    }
}

/// Capsule strip of past turns, mirroring the session tab strip's look.
private struct TurnStrip: View {
    let turns: [ACPTurn]
    let selectedID: UUID?
    let onSelect: (UUID) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(turns.enumerated()), id: \.element.id) { index, turn in
                    Button {
                        onSelect(turn.id)
                    } label: {
                        HStack(spacing: 6) {
                            TurnStatusMark(status: turn.status)
                            Text("\(index + 1) · \(turn.title)")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(AppFont.caption)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(
                            turn.id == selectedID ? Theme.surface : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .foregroundStyle(turn.id == selectedID ? Theme.text : Theme.secondaryText)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(turn.question.isEmpty ? turn.title : turn.question)
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 28)
        .background(Theme.panel)
    }
}

private struct TurnStatusMark: View {
    let status: ACPTurnStatus

    var body: some View {
        HStack(spacing: 6) {
            switch status {
            case .running:
                ProgressView().controlSize(.mini)
            case .completed:
                Circle().fill(Theme.success).frame(width: 6, height: 6)
            case .cancelled:
                Circle().fill(Theme.secondaryText).frame(width: 6, height: 6)
            case .failed:
                Circle().fill(Theme.danger).frame(width: 6, height: 6)
            }
            Text(status.label)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Theme.panel.opacity(0.8)))
    }
}

/// Live while the turn runs, collapsed to one summary line once it settles.
/// A turn with failures stays expanded and red so the errors stay readable.
private struct ToolActivitySection: View {
    let turn: ACPTurn
    let entries: [ACPConnectionModel.Entry]
    /// Nil = follow the automatic behavior (expanded while running or when
    /// something failed); clicking pins the opposite.
    @State private var manualExpansion: Bool?

    private var isExpanded: Bool {
        manualExpansion ?? (turn.status == .running || turn.toolSummary.hasFailed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                manualExpansion = !isExpanded
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "wrench.and.screwdriver")
                    Text(turn.toolSummary.label)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if turn.status == .running {
                        ProgressView().controlSize(.mini)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(AppFont.caption)
                .foregroundStyle(turn.toolSummary.hasFailed ? Theme.danger : Theme.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(entries) { entry in
                        ToolCallRow(entry: entry)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel.opacity(0.7)))
        .animation(AdbyMotion.snappy.animation, value: isExpanded)
    }
}

/// One tool call inside the expanded activity section.
private struct ToolCallRow: View {
    let entry: ACPConnectionModel.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: Self.icon(entry))
                Text(entry.text)
                    .font(AppFont.mono)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let status = entry.toolStatus, !status.isEmpty {
                    Text(status)
                        .font(AppFont.caption)
                        .foregroundStyle(status == "failed" ? Theme.danger : Theme.secondaryText)
                }
            }
            .font(AppFont.caption)
            .foregroundStyle(entry.toolStatus == "failed" ? Theme.danger : Theme.warning)
            ForEach(Array(entry.toolDetails.enumerated()), id: \.offset) { _, detail in
                ToolDetailBlock(detail: detail)
            }
            ForEach(entry.toolLocations, id: \.path) { location in
                Button {
                    SourceBrowser.shared.open(path: location.path, line: location.line ?? 1)
                } label: {
                    Label(
                        URL(fileURLWithPath: location.path).lastPathComponent
                            + (location.line.map { ":\($0)" } ?? ""),
                        systemImage: "arrow.right.circle"
                    )
                    .font(AppFont.caption)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private static func icon(_ entry: ACPConnectionModel.Entry) -> String {
        switch entry.toolKind {
        case "read": return "doc.text"
        case "edit": return "pencil"
        case "execute": return "terminal"
        case "fetch": return "globe"
        case "search": return "magnifyingglass"
        case "think": return "brain"
        default: return "wrench.and.screwdriver"
        }
    }
}

/// Assistant markdown rendered as a stable prefix plus an active tail, so
/// earlier paragraphs keep their view identity (and the reader's selection)
/// while the message streams. The boundary follows MarkdownLite's block
/// rules, so the two parts joined render exactly like the whole text.
struct SplitMarkdownText: View {
    let text: String

    var body: some View {
        let (stable, tail) = StreamSplit.split(text)
        VStack(alignment: .leading, spacing: 8) {
            if !stable.isEmpty {
                MarkdownTextView(text: stable)
            }
            if !tail.isEmpty {
                MarkdownTextView(text: tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One tool call's captured content: command output or a diff. Huge outputs
/// were truncated at ingestion; the notice between head and tail opens the
/// complete log from its temp file.
struct ToolDetailBlock: View {
    let detail: ACPConnectionModel.ToolDetail
    /// JSON-shaped output stays readable, and long output reads collapsed —
    /// Rune's transcript never dumps a wall of escaped text.
    @State private var expanded = false

    private static let collapsedLines = 10

    var body: some View {
        switch detail.kind {
        case .text:
            textBody
        case .diff:
            diffBody
        }
    }

    @ViewBuilder private var textBody: some View {
        if let head = detail.text, !head.isEmpty {
            let display = ToolOutputFormat.display(head)
            let collapsible = display.split(separator: "\n").count > Self.collapsedLines
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(display)
                        .font(AppFont.mono)
                        .textSelection(.enabled)
                        .lineLimit(collapsible && !expanded ? Self.collapsedLines : nil)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if collapsible {
                        Button(expanded ? L("Collapse Output") : L("Show Full Output")) {
                            expanded.toggle()
                        }
                        .buttonStyle(.borderless)
                        .font(AppFont.caption)
                    }
                    if detail.omittedBytes > 0 {
                        omittedNotice
                        if let tail = detail.tailText, !tail.isEmpty {
                            Text(ToolOutputFormat.display(tail))
                                .font(AppFont.mono)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 160)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.canvas))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.separator, lineWidth: 1))
        }
    }

    private var omittedNotice: some View {
        HStack(spacing: 8) {
            Text(L("Truncated · %@ KB omitted", String(detail.omittedBytes / 1024)))
                .font(AppFont.caption)
                .foregroundStyle(Theme.secondaryText)
            Spacer()
            if let url = detail.fullLogURL {
                Button(L("Open Full Log")) {
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(.borderless)
                .font(AppFont.caption)
                .help(L("Read the full output of this tool call"))
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        .background(Theme.panel.opacity(0.6))
    }

    private var diffBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let path = detail.path {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            if let old = detail.oldText, !old.isEmpty {
                Text(old)
                    .font(AppFont.mono)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(12)
                    .textSelection(.enabled)
            }
            if let new = detail.newText, !new.isEmpty {
                Text(new)
                    .font(AppFont.mono)
                    .foregroundStyle(Theme.success)
                    .lineLimit(12)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.canvas))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.separator, lineWidth: 1))
    }
}

/// Agent reasoning, collapsed to a single hint row by default: a long
/// thinking stream must not push the final answer off screen. The full text
/// stays selectable inside the disclosure.
private struct ThoughtRow: View {
    let text: String
    @State private var isExpanded = false

    private var preview: String {
        let trimmed = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard trimmed.count > 60 else { return trimmed }
        return String(trimmed.prefix(60)).trimmingCharacters(in: .whitespaces) + "…"
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text(text)
                .font(AppFont.caption)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                Text(isExpanded ? L("Reasoning") : preview.isEmpty ? L("Reasoning") : preview)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(AppFont.caption)
            .foregroundStyle(Theme.secondaryText)
        }
    }
}

// MARK: - Reading anchor

/// Shared state between the transcript and the AppKit probe. Programmatic
/// `scrollTo` must not be mistaken for a user scrolling up, so the view marks a
/// short window before it animates to the bottom.
final class TranscriptScrollController {
    var onFollowChange: (Bool) -> Void = { _ in }
    /// Live mirror of the view's follow flag, readable from AppKit callbacks.
    var isFollowing = true
    private var suppressUntil: TimeInterval = 0

    func suppressProgrammaticScroll() {
        suppressUntil = Date.timeIntervalSinceReferenceDate + 0.35
    }

    var isSuppressed: Bool {
        Date.timeIntervalSinceReferenceDate < suppressUntil
    }
}

/// Pure follow decision shared with the unit tests. `nil` means the change did
/// not move enough to update follow mode.
enum TranscriptScrollFollow {
    static func decision(
        previousY: CGFloat,
        y: CGFloat,
        atBottom: Bool,
        isSuppressed: Bool
    ) -> Bool? {
        // Our own follow scroll only moves down, so upward movement is always
        // the user — even while a stream keeps the suppression window warm.
        if y < previousY - 0.5 { return false }
        guard !isSuppressed else { return nil }
        guard abs(y - previousY) > 0.5 else { return nil }
        return atBottom
    }
}

/// macOS 14 has no SwiftUI scroll-position API. Probe the `NSScrollView` behind
/// the transcript: live-scroll notifications mean the user moved the content,
/// and `boundsDidChange` covers keyboard scrolling. User gestures pause the
/// follow mode; returning to the bottom resumes it.
struct ScrollFollowObserver: NSViewRepresentable {
    let controller: TranscriptScrollController
    var anchorKeeper: ReadingAnchorKeeper? = nil

    func makeNSView(context: Context) -> ScrollFollowProbeView {
        let view = ScrollFollowProbeView()
        view.controller = controller
        view.anchorKeeper = anchorKeeper
        return view
    }

    func updateNSView(_ view: ScrollFollowProbeView, context: Context) {
        view.controller = controller
        view.anchorKeeper = anchorKeeper
        view.attachIfNeeded()
    }
}

final class ScrollFollowProbeView: NSView {
    var controller: TranscriptScrollController?
    var anchorKeeper: ReadingAnchorKeeper?
    private weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var lastY: CGFloat = 0
    private var hasPosition = false
    private var attachAttempts = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            detach()
        } else {
            attachAttempts = 0
            attachIfNeeded()
        }
    }

    func attachIfNeeded() {
        guard window != nil else { return }
        guard let scrollView = findScrollView() else {
            // SwiftUI may not have inserted the NSScrollView yet.
            guard attachAttempts < 30 else { return }
            attachAttempts += 1
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.attachIfNeeded()
            }
            return
        }
        attachAttempts = 0
        guard scrollView !== self.scrollView else { return }
        detach()
        self.scrollView = scrollView
        scrollView.contentView.postsBoundsChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.boundsChanged()
        })
        for name in [NSScrollView.willStartLiveScrollNotification,
                     NSScrollView.didLiveScrollNotification,
                     NSScrollView.didEndLiveScrollNotification] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                self?.reportUserScroll()
            })
        }
        lastY = scrollView.contentView.bounds.origin.y
        hasPosition = true
    }

    private func detach() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        scrollView = nil
        hasPosition = false
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func findScrollView() -> NSScrollView? {
        var view: NSView? = superview
        while let current = view {
            if let scrollView = current as? NSScrollView { return scrollView }
            view = current.superview
        }
        return nil
    }

    private func boundsChanged() {
        guard let scrollView, let controller else { return }
        let clip = scrollView.contentView
        var y = clip.bounds.origin.y
        if let document = scrollView.documentView {
            let maxY = max(0, document.bounds.height - clip.bounds.height)
            // A lazy layout can briefly report content shorter than the
            // viewport; when our own follow scroll overshoots, recover instead
            // of leaving the window on an empty region.
            if controller.isSuppressed, y > maxY + 24 {
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: maxY))
                scrollView.reflectScrolledClipView(clip)
                y = maxY
            }
        }
        let previous = hasPosition ? lastY : y
        lastY = y
        hasPosition = true
        if let decision = TranscriptScrollFollow.decision(
            previousY: previous,
            y: y,
            atBottom: isAtBottom(clip),
            isSuppressed: controller.isSuppressed
        ) {
            controller.onFollowChange(decision)
        }
        if let document = scrollView.documentView {
            anchorKeeper?.trackVisibleTop(clip: clip, document: document)
        }
    }

    private func reportUserScroll() {
        guard let scrollView, let controller else { return }
        let clip = scrollView.contentView
        lastY = clip.bounds.origin.y
        hasPosition = true
        controller.onFollowChange(isAtBottom(clip))
        if let document = scrollView.documentView {
            anchorKeeper?.trackVisibleTop(clip: clip, document: document)
        }
    }

    private func isAtBottom(_ clip: NSClipView) -> Bool {
        guard let document = scrollView?.documentView else { return true }
        let maxY = max(0, document.bounds.height - clip.bounds.height)
        return clip.bounds.origin.y >= maxY - 8
    }
}

/// Keeps the reader's position when layout above the viewport changes
/// (streamed rows settle, the transcript is trimmed, the window resizes):
/// the topmost visible row is remembered with its offset, and whenever that
/// row moves in the document, the clip view is scrolled by the same delta.
@MainActor
final class ReadingAnchorKeeper {
    fileprivate final class WeakRow {
        weak var view: RowAnchorProbeView?
    }

    private var rows: [UUID: WeakRow] = [:]
    private var anchorID: UUID?
    private var anchorOffset: CGFloat = 0
    var isReading: () -> Bool = { false }
    var onProgrammaticAdjust: () -> Void = {}

    func clearAnchor() {
        anchorID = nil
        anchorOffset = 0
    }

    func register(_ id: UUID, _ view: RowAnchorProbeView) {
        if let existing = rows[id] {
            existing.view = view
        } else {
            let weak = WeakRow()
            weak.view = view
            rows[id] = weak
        }
    }

    /// Remembers the topmost visible row and its offset from the viewport top.
    func trackVisibleTop(clip: NSClipView, document: NSView) {
        guard isReading() else { return }
        var compacted: [UUID: WeakRow] = [:]
        let top = clip.bounds.minY
        let bottom = clip.bounds.maxY
        var best: (id: UUID, minY: CGFloat)?
        for (id, weak) in rows {
            guard let view = weak.view else { continue }
            compacted[id] = weak
            let frame = view.convert(view.bounds, to: document)
            guard frame.maxY > top, frame.minY < bottom else { continue }
            if best == nil || frame.minY > best!.minY {
                best = (id, frame.minY)
            }
        }
        rows = compacted
        if let best {
            anchorID = best.id
            anchorOffset = best.minY - top
        }
    }

    /// A row's layout moved (upstream content settled); if it is the anchor,
    /// compensate so the reader keeps seeing the same paragraph.
    func rowFrameChanged(_ view: RowAnchorProbeView) {
        guard let anchorID, view.entryID == anchorID, isReading(),
              let scrollView = view.enclosingScrollView,
              let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let newY = view.convert(view.bounds, to: document).minY
        let delta = newY - (clip.bounds.minY + anchorOffset)
        guard abs(delta) > 0.5 else { return }
        anchorOffset = newY - clip.bounds.minY
        onProgrammaticAdjust()
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// Invisible per-row probe reporting layout moves to the anchor keeper.
struct RowAnchorView: NSViewRepresentable {
    let entryID: UUID
    let keeper: ReadingAnchorKeeper

    func makeNSView(context: Context) -> RowAnchorProbeView {
        let view = RowAnchorProbeView()
        configure(view)
        return view
    }

    func updateNSView(_ view: RowAnchorProbeView, context: Context) {
        configure(view)
    }

    private func configure(_ view: RowAnchorProbeView) {
        view.entryID = entryID
        view.onFrameChange = { [weak keeper] row in
            keeper?.rowFrameChanged(row)
        }
        keeper.register(entryID, view)
    }
}

final class RowAnchorProbeView: NSView {
    var entryID: UUID?
    var onFrameChange: ((RowAnchorProbeView) -> Void)?
    private var observer: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        postsFrameChangedNotifications = true
        observer = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: self,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.onFrameChange?(self)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
/// How the ACP transcript is laid out.
enum ACPTranscriptDisplayMode: String, CaseIterable, Identifiable {
    /// Rune's linear reading: prompts, answers and tool calls in one flow.
    case stream
    /// The turn workbench: past turns in a strip, one stable reading area.
    case turns

    var id: String { rawValue }

    var label: String {
        switch self {
        case .stream: return L("Stream")
        case .turns: return L("Turn Reading")
        }
    }

    /// The mode a menu button offers next.
    var opposite: ACPTranscriptDisplayMode {
        self == .stream ? .turns : .stream
    }
}

#endif
