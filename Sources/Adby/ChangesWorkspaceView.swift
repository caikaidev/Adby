#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Inline Changes workspace. The file list is only shown in the exclusive
/// view; split and narrow windows switch files from the diff header instead.
struct ChangesPanel: View {
    enum Presentation { case listAndDiff, diffOnly }

    @ObservedObject var model: ChangesModel
    let mode: Presentation
    let visible: Bool
    let checkoutName: String
    @Binding var changesListWidth: Double
    let onExitTerminal: () -> Void
    let onNewWorktree: () -> Void

    @State private var showOutput = false
    @State private var listDragStart: Double?
    @StateObject private var fullscreen = DiffFullscreenController()

    private var entries: [GitChanges.Entry] {
        model.snapshot.entries.filter { $0.repository == model.repository }
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= WorkspaceFrames.compactChangesWidth
            let listWidth = min(max(changesListWidth.isFinite ? changesListWidth : WorkspaceFrames.defaultChangesListWidth,
                                    WorkspaceFrames.changesListWidthRange.lowerBound),
                                WorkspaceFrames.changesListWidthRange.upperBound)
            let showList = mode == .listAndDiff && wide &&
                geo.size.width >= WorkspaceFrames.defaultChangesListWidth + WorkspaceFrames.minimumDiffWidth + 6
            VStack(spacing: 0) {
                if model.loading && model.snapshot.entries.isEmpty {
                    ProgressView(L("Loading…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.isClean {
                    cleanState
                } else if model.snapshot.entries.isEmpty, !model.status.isEmpty {
                    failureState
                } else {
                    HStack(spacing: 0) {
                        if showList {
                            ChangesFileList(model: model,
                                            checkoutName: checkoutName,
                                            onNewWorktree: onNewWorktree)
                                .frame(width: min(listWidth, max(0, geo.size.width - WorkspaceFrames.minimumDiffWidth - 6)))
                            listDivider(height: geo.size.height, available: geo.size.width)
                        }
                        if mode == .diffOnly {
                            ChangesReviewPane(model: model, visible: visible, fullscreen: fullscreen,
                                              onExitTerminal: onExitTerminal)
                        } else {
                            ChangesDiffPane(model: model,
                                            compact: !wide,
                                            keyboardActive: visible,
                                            fullscreen: fullscreen,
                                            onExitTerminal: onExitTerminal)
                        }
                    }
                    commitBar
                    Divider()
                    selectionBar
                }
            }
            .background(Theme.surface)
        }
        .modifier(RollbackAlert(model: model))
        .alert(L("Push existing commits?"), isPresented: Binding(
            get: { model.pendingPush != nil }, set: { if !$0 { model.pendingPush = nil } }
        ), presenting: model.pendingPush) { confirmation in
            Button(L("Push")) { model.confirmPush(confirmation) }
            Button(L("Cancel"), role: .cancel) { model.pendingPush = nil }
        } message: { confirmation in
            Text(pushConfirmationMessage(confirmation))
        }
        .sheet(isPresented: $showOutput) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("Git Output")).font(.headline)
                Text(model.repository).font(.caption).textSelection(.enabled)
                ScrollView {
                    Text(model.actionResults[model.repository]?.output ?? "")
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack { Spacer(); Button(L("Done")) { showOutput = false } }
            }.padding(16).frame(width: 600, height: 360)
        }
        .onChange(of: model.repository) {
            fullscreen.close()
        }
    }

    private func listDivider(height: CGFloat, available: CGFloat) -> some View {
        Rectangle().fill(Theme.separator)
            .frame(width: 6, height: height)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture().onChanged { value in
                let start = listDragStart ?? changesListWidth
                listDragStart = start
                changesListWidth = min(max(start + value.translation.width, 180), 320)
            }.onEnded { _ in listDragStart = nil })
            .help(L("Drag to resize; double-click to restore the default"))
            .onTapGesture(count: 2) { changesListWidth = WorkspaceFrames.defaultChangesListWidth }
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            Text(L("%@ files selected", model.checkedPaths.count))
                .font(AppFont.caption)
                .foregroundStyle(Theme.secondaryText)
            if model.hasStagedOutsideSelection {
                Text("·").foregroundStyle(Theme.secondaryText)
                Text(L("Other staged files are not included"))
                    .font(AppFont.caption).foregroundStyle(Theme.warning)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let review = model.hookReview, review.repository == model.repository {
                HookReviewStatusRow(review: review)
            }
            if let result = model.actionResults[model.repository] {
                Button { showOutput = true } label: {
                    Label(result.succeeded ? L("Succeeded") : L("Failed"),
                          systemImage: result.succeeded ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(AppFont.caption)
                        .foregroundStyle(result.succeeded ? Theme.success : Theme.warning)
                }
                .buttonStyle(.borderless)
            }
            Menu {
                Button(L("Push…")) { model.preparePush() }
                    .disabled(!model.canPush)
                Toggle(L("Skip pre-push hook (--no-verify)"), isOn: $model.skipPrePushHook)
                Button(L("Refresh")) { model.refresh() }
                    .disabled(model.isPerformingAction)
                Button(L("New Worktree…")) { onNewWorktree() }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Git actions"))
            .accessibilityLabel(L("Git actions"))
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Theme.panel)
    }

    /// The commit message is an inline field, not a popover: a popover anchored
    /// to a button that disables itself while a refresh runs makes the field
    /// uneditable, and it does not exist at all in the compact/split layout.
    private var commitBar: some View {
        HStack(spacing: 8) {
            TextField(L("Commit message · selected files"), text: $model.commitMessage, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("git.commitMessage")
                .help(L("Commits the %@ selected files only.", model.checkedPaths.count))
            if model.checkedPaths.isEmpty, !model.selectablePaths.isEmpty {
                Button(L("Select all")) { model.setAllChecked(true) }
                    .disabled(model.loading || model.isPerformingAction)
                    .help(L("Include every changed file in the commit."))
            }
            if hasConflicts {
                Text(L("Resolve conflicts before committing"))
                    .font(AppFont.caption).foregroundStyle(Theme.warning)
                    .lineLimit(1)
            }
            Button(L("Commit")) { model.commit() }
                .disabled(!model.canCommit)
                .help(L("Commit the selected files with this message."))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.panel)
    }

    private var hasConflicts: Bool {
        model.snapshot.entries.contains { $0.repository == model.repository && $0.area == .conflict }
    }

    private var cleanState: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle").font(.system(size: 26)).foregroundStyle(Theme.success)
            Text(L("Working tree clean")).font(.headline)
            if !checkoutName.isEmpty {
                Text(checkoutName).font(AppFont.caption.monospaced()).foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 8) {
                if mode == .listAndDiff {
                    Button(L("Back to Terminal")) { onExitTerminal() }
                }
                Menu {
                    Button(L("Push…")) { model.preparePush() }
                        .disabled(!model.canPush)
                    Toggle(L("Skip pre-push hook (--no-verify)"), isOn: $model.skipPrePushHook)
                    Button(L("Refresh")) { model.refresh() }
                        .disabled(model.isPerformingAction)
                    Button(L("New Worktree…")) { onNewWorktree() }
                } label: {
                    Text(L("Git actions"))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if let review = model.hookReview, review.repository == model.repository {
                HookReviewStatusRow(review: review)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var failureState: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text(model.status).multilineTextAlignment(.center).textSelection(.enabled)
            Button(L("Retry")) { model.refresh() }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func pushConfirmationMessage(_ confirmation: ChangesModel.PushConfirmation) -> String {
        let target = confirmation.target
        var message = L("Repository: %@\nBranch: %@\nTarget: %@ → %@\nCommit: %@\nNo new commit will be created.",
                        target.repository, target.branch, target.remote,
                        target.remoteRef, String(target.head.prefix(12)))
        if target.setsUpstream {
            message += "\n\n" + L("No upstream is configured. Push to the same-name remote branch and set it as upstream after success.")
        }
        if confirmation.skipHook {
            message += "\n\n" + L("Local pre-push hooks will be skipped. Remote checks still apply.")
        } else {
            message += "\n\n" + L("If a local pre-push hook runs, its review and Y/N prompt appear in the app.")
        }
        return message
    }
}

private struct ChangesFileList: View {
    @ObservedObject var model: ChangesModel
    let checkoutName: String
    let onNewWorktree: () -> Void
    @State private var listHeight: CGFloat?

    private var entries: [GitChanges.Entry] {
        model.snapshot.entries.filter { $0.repository == model.repository }
    }
    private var groups: [(GitChanges.Area, [GitChanges.Entry])] {
        GitChanges.Area.allCases.compactMap { area in
            let rows = entries.filter { $0.area == area }
            return rows.isEmpty ? nil : (area, rows)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L("Changes")).font(AppFont.caption.weight(.semibold))
                if model.loading { ProgressView().controlSize(.small).scaleEffect(0.6) }
                if !model.snapshot.unavailableRoots.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10)).foregroundStyle(Theme.warning)
                        .help(model.status)
                }
                Spacer(minLength: 2)
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .disabled(model.isPerformingAction)
                    .help(L("Refresh"))
                    .accessibilityLabel(L("Refresh"))
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            if model.snapshot.repositories.count > 1 {
                Picker(L("Repository"), selection: Binding(get: { model.repository }, set: { model.chooseRepository($0) })) {
                    ForEach(model.snapshot.repositories, id: \.self) { path in
                        Text(repositoryTitle(path)).tag(path)
                    }
                }
                .labelsHidden()
                .padding(.horizontal, 8).padding(.bottom, 4)
                .help(model.repository)
                .disabled(model.isPerformingAction)
            }
            Divider()
            HStack {
                Toggle(L("Select all"), isOn: Binding(get: { model.allFilesChecked },
                                                     set: { model.setAllChecked($0) }))
                    .toggleStyle(.checkbox)
                    .disabled(model.loading || model.isPerformingAction || model.selectablePaths.isEmpty)
                Spacer(minLength: 0)
                Text("\(entries.count)").foregroundStyle(Theme.secondaryText).monospacedDigit()
            }
            .font(AppFont.caption)
            .padding(.horizontal, 8).padding(.vertical, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.0) { area, rows in
                        Text(area.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                        ForEach(rows) { entry in
                            row(entry)
                        }
                    }
                }
                .padding(.bottom, 8)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { listHeight = $0 }
            }
        }
        .background(Theme.panel)
    }

    private func row(_ entry: GitChanges.Entry) -> some View {
        let selected = model.selected?.id == entry.id
        return HStack(spacing: 5) {
            FileCommitCheckbox(model: model, entry: entry)
            Button { model.select(entry) } label: {
                HStack(spacing: 5) {
                    Text(entry.status)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 20)
                    Text(entry.path)
                        .font(.system(size: 12))
                        .lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(entry.absolutePath)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(selected ? Theme.selection : Color.clear)
        .contentShape(Rectangle())
        .contextMenu { GitFileMenu(model: model, entry: entry) }
    }

    private func repositoryTitle(_ path: String) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        let duplicates = model.snapshot.repositories.filter { URL(fileURLWithPath: $0).lastPathComponent == name }
        return duplicates.count > 1 ? path : name
    }
}

private struct ChangesDiffPane: View {
    @ObservedObject var model: ChangesModel
    let compact: Bool
    let keyboardActive: Bool
    @ObservedObject var fullscreen: DiffFullscreenController
    let onExitTerminal: () -> Void

    private var entries: [GitChanges.Entry] {
        model.snapshot.entries.filter { $0.repository == model.repository }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ChangesDiffBody(model: model)
        }
        .background(Theme.surface)
        .background(DiffFileKeys(model: model, active: keyboardActive))
        .onExitCommand { onExitTerminal() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            if compact {
                // The file list is hidden in this layout, so the header carries
                // the selected file's commit checkbox itself.
                if let entry = model.selected {
                    FileCommitCheckbox(model: model, entry: entry)
                }
                fileSelector
            } else {
                Text(model.selected?.path ?? L("Select a changed file"))
                    .font(AppFont.caption.monospaced())
                    .lineLimit(1).truncationMode(.head)
                    .help(model.selected?.absolutePath ?? "")
            }
            Spacer(minLength: 4)
            Button { model.moveDiff(by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(model.adjacentDiff(by: -1) == nil)
                .help(L("Previous file (↑)"))
                .accessibilityLabel(L("Previous file (↑)"))
            Button { model.moveDiff(by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(model.adjacentDiff(by: 1) == nil)
                .help(L("Next file (↓)"))
                .accessibilityLabel(L("Next file (↓)"))
            if model.snapshot.repositories.count > 1 {
                Menu {
                    ForEach(model.snapshot.repositories, id: \.self) { path in
                        Button(URL(fileURLWithPath: path).lastPathComponent) { model.chooseRepository(path) }
                    }
                } label: { Image(systemName: "folder") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help(model.repository)
            }
            Button(L("Open source preview")) {
                guard let entry = model.selected else { return }
                SourceBrowser.shared.open(path: entry.absolutePath, line: 1)
            }
            .disabled(model.selected == nil || model.selected?.status == "D")
            if !model.isPerformingAction {
                Button {
                    fullscreen.sourceWindow = NSApp.keyWindow
                    fullscreen.hunk = model.hunk
                    fullscreen.present(model: model)
                } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .disabled(model.selected == nil)
                .help(L("Show diff full screen"))
                .accessibilityLabel(L("Show diff full screen"))
            }
            Button { onExitTerminal() } label: { Image(systemName: "terminal") }
                .help(L("Back to Terminal"))
                .accessibilityLabel(L("Back to Terminal"))
        }
        .font(AppFont.caption)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .frame(height: 30)
        .contextMenu {
            if let entry = model.selected { GitFileMenu(model: model, entry: entry) }
        }
    }

    private var fileSelector: some View {
        Menu {
            ForEach(entries) { entry in
                Button {
                    model.select(entry)
                    NSApp.keyWindow?.makeFirstResponder(nil)
                } label: {
                    Text("\(entry.status)  \(entry.path)")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.selected.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? L("Select a changed file"))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(maxWidth: 280, alignment: .leading)
        .help(model.selected?.absolutePath ?? "")
    }
}

private struct ChangesDiffBody: View {
    @ObservedObject var model: ChangesModel

    private var hunks: [Int] {
        model.preview.rows.filter { $0.header && $0.oldText.hasPrefix("@@") }.map(\.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.loadingPreview {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.selected == nil {
                Text(L("Select a changed file"))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.preview.notice.isEmpty {
                ScrollView {
                    Text(model.preview.notice).textSelection(.enabled).padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        HStack {
                            Text(model.selected?.area == .staged ? "HEAD" :
                                    (model.selected?.area == .untracked ? "—" : L("Index")))
                            Spacer()
                            Button { model.hunk = max(0, model.hunk - 1); jump(proxy) } label: { Image(systemName: "chevron.up") }
                                .disabled(hunks.isEmpty || model.hunk == 0).help(L("Previous change"))
                                .accessibilityLabel(L("Previous change"))
                            Button { model.hunk = min(hunks.count - 1, model.hunk + 1); jump(proxy) } label: { Image(systemName: "chevron.down") }
                                .disabled(hunks.isEmpty || model.hunk >= hunks.count - 1).help(L("Next change"))
                                .accessibilityLabel(L("Next change"))
                            Spacer()
                            Text(model.selected?.area == .staged ? L("Index") : L("Working tree"))
                        }
                        .font(AppFont.caption)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        Divider()
                        GeometryReader { geometry in
                            ScrollView([.horizontal, .vertical]) {
                                ChangesDiffRows(rows: model.preview.rows,
                                                width: max(geometry.size.width, 760))
                                    .frame(minHeight: geometry.size.height, alignment: .topLeading)
                            }
                        }
                    }
                    .onAppear { jump(proxy) }
                    .onChange(of: model.hunk) { jump(proxy) }
                    .onChange(of: model.selected?.id) {
                        proxy.scrollTo(0, anchor: .top)
                    }
                }
            }
        }
        .simultaneousGesture(TapGesture().onEnded { NSApp.keyWindow?.makeFirstResponder(nil) })
    }

    private func jump(_ proxy: ScrollViewProxy) {
        if hunks.indices.contains(model.hunk) { proxy.scrollTo(hunks[model.hunk], anchor: .top) }
    }
}

/// Two-column diff rows shared by the single-file pane, the continuous review
/// column and full screen. Row ids stay attached so hunk anchors keep working.
private struct ChangesDiffRows: View {
    let rows: [GitChanges.Row]
    let width: CGFloat

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(rows) { row in
                rowView(row).id(row.id)
            }
        }
    }

    @ViewBuilder private func rowView(_ row: GitChanges.Row) -> some View {
        if row.header {
            Text(row.oldText).font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.secondaryText).padding(.vertical, 4)
                .frame(width: width, alignment: .leading)
                .background(Theme.accent.opacity(0.12))
        } else {
            HStack(alignment: .top, spacing: 0) {
                cell(line: row.oldLine, text: row.oldText, other: row.newText,
                     changed: row.changed, color: Theme.diffRemoved, width: width / 2)
                cell(line: row.newLine, text: row.newText, other: row.oldText,
                     changed: row.changed, color: Theme.diffAdded, width: width / 2)
            }
        }
    }

    private func cell(line: Int?, text: String, other: String, changed: Bool, color: Color, width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Text(line.map(String.init) ?? "").foregroundStyle(Theme.secondaryText).frame(width: 38, alignment: .trailing)
            Text(highlight(text, other: other, changed: changed, color: color))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 2).padding(.trailing, 5)
        .frame(width: width, alignment: .leading)
        .background(changed && line != nil ? color.opacity(0.45) : .clear)
    }

    private func highlight(_ text: String, other: String, changed: Bool, color: Color) -> AttributedString {
        let text = text.replacingOccurrences(of: "\r", with: "␍")
        let other = other.replacingOccurrences(of: "\r", with: "␍")
        guard changed, !text.isEmpty else { return AttributedString(text) }
        let a = Array(text), b = Array(other)
        var prefix = 0, suffix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
        while suffix < min(a.count, b.count) - prefix,
              a[a.count - suffix - 1] == b[b.count - suffix - 1] { suffix += 1 }
        var result = AttributedString(String(a.prefix(prefix)))
        var change = AttributedString(String(a[prefix..<(a.count - suffix)]))
        change.backgroundColor = color.opacity(0.65)
        result += change
        result += AttributedString(String(a.suffix(suffix)))
        return result
    }
}

/// The split view's right pane: one scrolling review of every changed file.
/// Only sections near the viewport ask for their diff, so opening Changes does
/// not run one Git process per file, and each file can still open full screen.
private struct ChangesReviewPane: View {
    @ObservedObject var model: ChangesModel
    let visible: Bool
    @ObservedObject var fullscreen: DiffFullscreenController
    let onExitTerminal: () -> Void

    @State private var collapsed: Set<String> = []
    @State private var scrollTarget: String?

    private var entries: [GitChanges.Entry] {
        model.snapshot.entries.filter { $0.repository == model.repository }
    }
    private var allCollapsed: Bool {
        !entries.isEmpty && entries.allSatisfy { collapsed.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if entries.isEmpty {
                Text(model.loading ? L("Loading…") : L("Select a changed file"))
                    .font(AppFont.callout)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ScrollView([.horizontal, .vertical]) {
                            LazyVStack(spacing: 0) {
                                ForEach(entries) { entry in
                                    ChangesReviewSection(model: model, entry: entry,
                                                         width: max(geo.size.width, 760),
                                                         collapsed: $collapsed, fullscreen: fullscreen)
                                        .id(entry.id)
                                }
                            }
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height,
                                   alignment: .topLeading)
                        }
                        .defaultScrollAnchor(.top)
                        .scrollBounceBehavior(.basedOnSize)
                        .onChange(of: scrollTarget) { _, target in
                            guard let target else { return }
                            proxy.scrollTo(target, anchor: .top)
                            scrollTarget = nil
                        }
                        .onChange(of: entries.map(\.id)) {
                            guard let first = entries.first else { return }
                            proxy.scrollTo(first.id, anchor: .top)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
        .background(DiffFileKeys(model: model, active: visible))
        .onExitCommand { onExitTerminal() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(entries) { entry in
                    Button {
                        collapsed.remove(entry.id)
                        scrollTarget = entry.id
                    } label: {
                        Text("\(entry.status)  \(entry.path)")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(L("%@ changes", entries.count))
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Select a changed file"))
            Button(allCollapsed ? L("Expand All") : L("Collapse All")) {
                if allCollapsed { collapsed.removeAll() } else { collapsed = Set(entries.map(\.id)) }
            }
            .disabled(entries.isEmpty)
            Spacer(minLength: 4)
            Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .disabled(model.loading || model.isPerformingAction)
                .help(L("Refresh"))
                .accessibilityLabel(L("Refresh"))
            Button { onExitTerminal() } label: { Image(systemName: "terminal") }
                .help(L("Back to Terminal"))
                .accessibilityLabel(L("Back to Terminal"))
        }
        .font(AppFont.caption)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .frame(height: 30)
    }

}

/// One file section of the continuous review. It only reloads while it is on
/// screen, so a long change set does not keep every file's Git diff hot.
private struct ChangesReviewSection: View {
    @ObservedObject var model: ChangesModel
    let entry: GitChanges.Entry
    let width: CGFloat
    @Binding var collapsed: Set<String>
    @ObservedObject var fullscreen: DiffFullscreenController

    @State private var onScreen = false

    private var isCollapsed: Bool { collapsed.contains(entry.id) }
    private var preview: GitChanges.Preview? { model.filePreviews[entry.id] }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !isCollapsed {
                if let preview {
                    if preview.notice.isEmpty {
                        ChangesDiffRows(rows: preview.rows, width: width)
                    } else {
                        Text(preview.notice)
                            .font(AppFont.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(width: width, alignment: .leading)
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: width, height: 36)
                }
            }
        }
        .onAppear {
            onScreen = true
            model.requestFilePreview(entry)
        }
        .onDisappear { onScreen = false }
        .onChange(of: model.previewRevision) {
            if onScreen { model.requestFilePreview(entry, force: true) }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            FileCommitCheckbox(model: model, entry: entry)
            Button {
                if isCollapsed { collapsed.remove(entry.id) } else { collapsed.insert(entry.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9)).frame(width: 12)
                    Text(entry.status)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(statusColor)
                        .frame(width: 12)
                    Text(entry.path)
                        .font(AppFont.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(entry.absolutePath)
                }
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            if let preview, preview.notice.isEmpty {
                diffStats(preview)
            }
            Button {
                model.select(entry)
                fullscreen.sourceWindow = NSApp.keyWindow
                fullscreen.hunk = model.hunk
                fullscreen.present(model: model)
            } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .disabled(entry.status == "D" || preview?.notice.isEmpty == false)
                .help(L("Show diff full screen"))
                .accessibilityLabel(L("Show diff full screen"))
            Button {
                SourceBrowser.shared.open(path: entry.absolutePath, line: 1)
            } label: { Image(systemName: "text.magnifyingglass") }
                .disabled(entry.status == "D")
                .help(L("Open source preview"))
                .accessibilityLabel(L("Open source preview"))
        }
        .font(AppFont.caption)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(Theme.panel)
        .contextMenu { GitFileMenu(model: model, entry: entry) }
    }

    private func diffStats(_ preview: GitChanges.Preview) -> some View {
        let added = preview.rows.filter { $0.changed && $0.newLine != nil }.count
        let removed = preview.rows.filter { $0.changed && $0.oldLine != nil }.count
        return HStack(spacing: 5) {
            Text("+\(added)").foregroundStyle(Theme.success)
            Text("-\(removed)").foregroundStyle(Theme.danger)
        }
        .font(AppFont.caption.monospacedDigit())
    }

    private var statusColor: Color {
        switch entry.status {
        case "A", "?": return Theme.success
        case "D": return Theme.danger
        default: return Theme.warning
        }
    }
}

/// The per-file commit checkbox shared by the file list, the split review
/// section headers and the narrow exclusive diff header. Every layout offers
/// the same commit scope control, wired through the same binding.
struct FileCommitCheckbox: View {
    @ObservedObject var model: ChangesModel
    let entry: GitChanges.Entry

    var body: some View {
        Toggle(L("Include %@ in commit", entry.path), isOn: Self.commitBinding(model, entry))
            .labelsHidden().toggleStyle(.checkbox)
            .accessibilityIdentifier("git.include." + entry.area.rawValue + "." + entry.path)
            .help(L("Include all current changes in this file, including unstaged edits."))
            .disabled(model.loading || model.isPerformingAction || entry.area == .conflict)
    }

    /// The binding every layout's checkbox holds. The tests flip it directly,
    /// so "checking the box narrows the commit scope" stays covered without
    /// driving SwiftUI UI from a unit-test host.
    @MainActor
    static func commitBinding(_ model: ChangesModel, _ entry: GitChanges.Entry) -> Binding<Bool> {
        Binding(get: { model.checkedPaths.contains(entry.path) },
                set: { model.setChecked($0, entry: entry) })
    }
}
#endif
