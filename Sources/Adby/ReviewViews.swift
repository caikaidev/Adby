#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

extension DesignReview.Severity {
    var color: Color { Color(nsColor: ReviewRenderer.color(self)) }
}

/// Transparent layer that takes only right-clicks and reports them in its own top-left
/// coordinates; every other event falls through to the SwiftUI views underneath.
struct RightClickCatcher: NSViewRepresentable {
    let onRightClick: (CGPoint) -> Void

    final class CatcherView: NSView {
        var onRightClick: ((CGPoint) -> Void)?
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let type = NSApp.currentEvent?.type, type == .rightMouseDown || type == .rightMouseUp else { return nil }
            return super.hitTest(point)
        }

        override func rightMouseDown(with event: NSEvent) {}

        // Acting on mouse-up: a transient popover opened during mouse-down is closed again
        // by the matching mouse-up.
        override func rightMouseUp(with event: NSEvent) {
            onRightClick?(convert(event.locationInWindow, from: nil))
        }
    }

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.onRightClick = onRightClick }
}

/// A property row with a hover "annotate" button and the same action in its context menu.
struct AnnotatableRow<Content: View>: View {
    let action: (() -> Void)?
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        if let action {
            HStack(spacing: 4) {
                content()
                Button(action: action) {
                    Image(systemName: "text.bubble").font(.system(size: 12))
                        .foregroundStyle(hovering ? Theme.accent : Theme.secondaryText)
                }
                .buttonStyle(.borderless)
                .opacity(hovering ? 1 : 0.4)
                .help(L("Annotate this item; its actual value is filled in automatically"))
            }
            .onHover { hovering = $0 }
            .contextMenu { Button(L("Annotate This Item"), action: action) }
        } else {
            content()
        }
    }
}

/// Numbered pin, as on the canvas and in exported images.
struct PinBadge: View {
    let number: Int
    let severity: DesignReview.Severity
    var size: CGFloat = 20
    var highlighted = false

    var body: some View {
        Text("\(number)")
            .font(.system(size: size * (number >= 100 ? 0.45 : 0.58), weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(severity.color))
            .overlay(Circle().stroke(Color.white, lineWidth: highlighted ? 2.5 : 1.5))
            .shadow(color: .black.opacity(0.35), radius: highlighted ? 3 : 1.5)
    }
}

// MARK: Editor

struct AnnotationEditor: View {
    @ObservedObject var inspector: PageInspectorModel
    @FocusState private var commentFocused: Bool

    private var comment: Binding<String> {
        Binding(get: { inspector.draft?.comment ?? "" }, set: {
            guard !inspector.isReviewBusy else { return }
            if inspector.draft?.comment != $0 { inspector.draft?.comment = $0 }
            if inspector.reviewSaveState != .pending { inspector.reviewSaveState = .pending }
        })
    }

    var body: some View {
        if let draft = inspector.draft {
            content(draft)
        }
    }

    private func content(_ draft: ReviewDraft) -> some View {
        let number = inspector.review.annotation(draft.id)?.number
        let canSave = !draft.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !draft.expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(draft.isNew ? L("New Annotation") : L("Edit Annotation #%@", number ?? 0)).font(.system(size: 15, weight: .semibold))
                Text(draft.target.displayName).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondaryText)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            // Older reviews may have a separate expectation. Keep it visible and unchanged.
            if !draft.expected.isEmpty {
                Text(L("Expected: %@", draft.expected))
                    .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: comment)
                    .font(.system(size: 13))
                    .accessibilityLabel(L("Describe what needs to change and the expected result"))
                    .focused($commentFocused)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                // Native marked text can appear before TextEditor updates its SwiftUI binding.
                if draft.comment.isEmpty && !commentFocused {
                    Text(L("Describe what needs to change and the expected result"))
                        .foregroundStyle(Theme.secondaryText).padding(.horizontal, 9).padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 120)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.separator))
            HStack(spacing: 8) {
                if !draft.isNew {
                    Button(L("Delete"), role: .destructive) { inspector.deleteAnnotation(draft.id) }
                }
                Spacer()
                Button(L("Cancel")) { inspector.cancelDraft() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? L("Add Annotation") : L("Save")) { Task { await inspector.finishReviewEditing() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSave)
                    .help(L("⌘↩ to save. Clicking outside the editor in this inspector also saves what you entered"))
            }
            if case .failed(let message) = inspector.reviewSaveState {
                Text(message).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 13))
        .padding(14)
        .frame(width: 420)
        .disabled(inspector.isReviewBusy)
        .interactiveDismissDisabled(inspector.isReviewBusy)
        .onAppear { if draft.isNew { DispatchQueue.main.async { commentFocused = true } } }
    }

}

// MARK: Review tab

struct ReviewTab: View {
    @ObservedObject var inspector: PageInspectorModel
    @EnvironmentObject private var adby: AdbyModel
    @EnvironmentObject private var acp: ACPConnectionModel
    @EnvironmentObject private var terminals: TerminalWorkspace
    @EnvironmentObject private var reviewLoop: ReviewAgentLoopCoordinator
    @EnvironmentObject private var agentSessions: AgentSessionStore
    @Environment(\.openWindow) private var openWindow
    @State private var confirmDelete = false
    @State private var pageToDelete: DesignReview.Page?
    @State private var agentPreview: AgentPreviewPayload?
    @State private var isPreparingAgent = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            header
            if let result = reviewLoop.checkResult {
                checkResultPanel(result)
            }
            if inspector.review.pages.isEmpty {
                (Text(L("Press A or click Annotate in the toolbar to enter annotation mode: click a view to comment on it, or drag on the screenshot to select an area without views (Compose, WebView, images). Click the "))
                    + Text(Image(systemName: "text.bubble"))
                    + Text(L(" button at the right of any property row to annotate that property directly. Annotations are saved automatically, so you can stop and continue later.")))
                    .font(.system(size: 13)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(inspector.review.pages.enumerated()), id: \.element.id) { index, page in
                pageSection(index, page)
            }
        }
        .allowsHitTesting(!inspector.isReviewBusy)
        .alert(L("Delete This Design Review?"), isPresented: $confirmDelete) {
            Button(L("Delete"), role: .destructive) { Task { await inspector.deleteCurrentReview() } }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("The saved annotations and screenshots will be deleted. Exported folders are not affected."))
        }
        .alert(L("Delete This Page and Its Annotations"), isPresented: Binding(
            get: { pageToDelete != nil }, set: { if !$0 { pageToDelete = nil } }), presenting: pageToDelete) { page in
            Button(L("Delete"), role: .destructive) { inspector.removePage(page.id) }
            Button(L("Cancel"), role: .cancel) {}
        }
        .sheet(item: $agentPreview) { payload in
            ReviewAgentPreviewSheet(package: payload.package,
                                     directoryContext: payload.directoryContext,
                                     tapCheckCommand: acp.advertisedCommand(prefix: "tap-check")?.name,
                                     onCancel: { agentPreview = nil },
                                     onSend: { choice, options in
                                         sendAgentPackage(payload.package, directory: choice, options: options)
                                     })
        }
        .sheet(item: verificationBinding) { payload in
            ReviewVerificationSheet(inspector: inspector, payload: payload,
                                    onCancel: { reviewLoop.verification = nil },
                                    onApply: { ids in applyVerification(payload, ids: ids) },
                                    onSend: { sendVerificationMessage(payload) })
        }
    }

    /// `@EnvironmentObject` offers no projected binding; the sheet needs one
    /// that reads and clears the coordinator's verification payload.
    private var verificationBinding: Binding<VerificationPayload?> {
        Binding(get: { reviewLoop.verification }, set: { reviewLoop.verification = $0 })
    }

    private var header: some View {
        let review = inspector.review
        let counts = DesignReview.Severity.allCases.map { s in
            (s, review.pages.reduce(0) { $0 + $1.annotations.filter { $0.severity == s }.count })
        }.filter { $0.1 > 0 }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                TextField(review.displayTitle, text: Binding(get: { inspector.reviewTitle }, set: inspector.setReviewTitle))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 14, weight: .semibold))
                    .onSubmit { Task { await inspector.flushReviewTitle() } }
                    .disabled(!inspector.reviewReady || inspector.isReviewBusy)
                Menu(L("Design Review")) {
                    Button(L("New Design Review")) { Task { await inspector.newReview() } }
                    Button(L("Show Storage Folder in Finder")) {
                        let folder = try? inspector.reviewRepository.folder(inspector.review.id)
                        let target = folder ?? inspector.reviewRepository.root
                        NSWorkspace.shared.activateFileViewerSelecting([target])
                    }
                    Button(L("Relocate Current Review Project…")) { adby.chooseReviewProjectLocation() }
                        .disabled(review.projectID == nil)
                    Divider()
                    Button(L("Delete This Design Review…")) { confirmDelete = true }.disabled(review.pages.isEmpty)
                }
                .fixedSize()
                .disabled(!inspector.reviewReady)
            }
            HStack(spacing: 8) {
                Text(L("%@ pages · %@ annotations", review.pages.count, review.annotationCount))
                ForEach(counts, id: \.0) { s, n in
                    HStack(spacing: 3) {
                        Circle().fill(s.color).frame(width: 7, height: 7)
                        Text("\(s.label) \(n)")
                    }
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
            HStack(spacing: 8) {
                Button { exportFolder() } label: { Label(L("Export Folder…"), systemImage: "square.and.arrow.up") }
                    .help(L("Generates review.md, review.json and images/"))
                Button { prepareAgentSend() } label: { Label(L("Send to Agent…"), systemImage: "paperplane") }
                    .help(L("Writes a copy to Application Support and places it in the ACP agent composer for confirmation"))
                    .disabled(inspector.review.annotationCount == 0 || isPreparingAgent)
                Button { runVerifyFixes() } label: { Label(L("Verify Fixes…"), systemImage: "checkmark.seal") }
                    .help(L("Captures the page currently shown on the device and compares each annotation with its acceptance criteria"))
                    .disabled(inspector.review.annotationCount == 0 || reviewLoop.isVerifying)
                Spacer(minLength: 0)
                if inspector.screenshot != nil && inspector.currentPageID == nil {
                    Button(L("Add Current Screenshot")) { Task { await inspector.addCurrentPage() } }
                        .help(L("Add the current screenshot to the design review as a new page (this happens automatically on the first annotation)"))
                }
            }
            .controlSize(.small)
            .disabled(!inspector.reviewReady)
            HStack {
                Text(saveLabel).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                Spacer()
                Button(L("Undo Annotation Change")) { Task { await inspector.undoReviewChange() } }
                    .disabled(!inspector.reviewSnapshot.canUndo || !inspector.reviewReady)
                    .controlSize(.small)
            }
            if case .failed(let message) = inspector.reviewSaveState {
                Text(message).font(.system(size: 12)).foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("Retry")) {
                    Task {
                        if inspector.reviewReady { _ = await inspector.finishReviewEditing() }
                        else { _ = await inspector.openReviewProject(inspector.initialReviewProjectPath) }
                    }
                }
            }
        }
        .padding(12)
        .glassCard()
    }

    private var saveLabel: String {
        switch inspector.reviewSaveState {
        case .loading: return L("Loading design reviews…")
        case .saving: return L("Saving…")
        case .pending: return L("Unsaved changes")
        case .saved: return L("Saved")
        case .failed: return L("Unable to save the design review")
        }
    }

    private func pageSection(_ index: Int, _ page: DesignReview.Page) -> some View {
        let current = page.id == inspector.currentPageID
        return LazyVStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L("Page %@", index + 1)).font(.system(size: 13, weight: .semibold))
                Text(page.title).font(.system(size: 13, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                if current {
                    Text(L("Current Screenshot")).font(.system(size: 11)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                }
                Spacer(minLength: 4)
                Text(Self.dateFormatter.string(from: page.capturedAt)).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                Menu {
                    Button(L("Delete This Page and Its Annotations"), role: .destructive) { pageToDelete = page }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if page.annotations.isEmpty {
                Text(L("No annotations on this page yet")).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
            ForEach(page.annotations) { a in
                AnnotationRow(inspector: inspector, annotation: a, page: page, isCurrentPage: current,
                              isFirst: a.id == page.annotations.first?.id, isLast: a.id == page.annotations.last?.id,
                              onSendToAgent: { prepareAgentSend(annotationID: a.id) })
            }
        }
    }

    private func exportFolder() {
        let key = "adby.review.skipSensitiveWarning"
        if !UserDefaults.standard.bool(forKey: key) {
            let alert = NSAlert()
            alert.messageText = L("Exported screenshots may contain sensitive information")
            alert.informativeText = L("Screenshots are written to the export folder as they are and may contain chat messages, accounts, phone numbers and more. Check them before sharing or committing them to a repository; the export folder is not added to git automatically.")
            alert.addButton(withTitle: L("Continue Exporting"))
            alert.addButton(withTitle: L("Cancel"))
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = L("Don't Show Again")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: key) }
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Export Here")
        panel.message = L("A folder named %@ will be created in the selected folder", DesignReview.folderName(for: inspector.review, date: Date()))
        if !inspector.projectPath.isEmpty { panel.directoryURL = URL(fileURLWithPath: inspector.projectPath) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            guard let folder = await inspector.exportReview(to: url) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent("review.md")])
        }
    }

    /// The first send warns that the review leaves the app and may be processed
    /// by the agent's AI service.
    private func confirmAgentSend() -> Bool {
        let key = "adby.review.skipAgentWarning"
        if UserDefaults.standard.bool(forKey: key) { return true }
        let alert = NSAlert()
        alert.messageText = L("The design review will be sent to the AI agent")
        alert.informativeText = L("The Markdown, screenshots and measured values are placed in the agent composer and sent only when you submit them. The agent may process them with its AI service. Screenshots can contain chat messages, accounts, phone numbers and more.")
        alert.addButton(withTitle: L("Continue"))
        alert.addButton(withTitle: L("Cancel"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L("Don't Show Again")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: key) }
        return true
    }

    /// Exports a disposable copy under Application Support and opens the preview.
    private func prepareAgentSend(annotationID: String? = nil) {
        guard !isPreparingAgent, inspector.review.annotationCount > 0 else { return }
        guard confirmAgentSend() else { return }
        // Start the automatic connect while the preview is open, so sending
        // usually finds the agent ready instead of asking the user to connect.
        if !acp.isConnected { openWindow(id: ACPConnectionView.windowID) }
        isPreparingAgent = true
        Task { @MainActor in
            defer { isPreparingAgent = false }
            guard await inspector.finishReviewEditing(), await inspector.persistCurrentFragments() else { return }
            let session = inspector.review
            // review.md and review.json take two of the six attachment slots.
            // Unknown until connected: prepare optimistically and re-check at send.
            let options = ReviewAgentPrompt.Options(
                includeImages: acp.isConnected ? acp.supportsImages : true,
                maxImages: max(0, ACPConnectionModel.maxAttachments - 2)
            )
            do {
                let package = try await ReviewAgentPackager.prepare(
                    session: session, repository: inspector.reviewRepository,
                    annotationID: annotationID, options: options
                )
                let directories = terminals.directoryContext(
                    projectPath: adby.projectPath,
                    agentSessionPaths: agentSessions.entries.map(\.checkoutPath),
                    rememberedPath: inspector.review.fixCheckoutPath
                )
                agentPreview = AgentPreviewPayload(package: package, directoryContext: directories)
            } catch {
                inspector.status = L("Preparing the agent package failed: %@", error.localizedDescription)
                DiagnosticLog.shared.error("review", inspector.status)
            }
        }
    }

    /// Opens the agent window and waits for a conversation's automatic
    /// connection, so the composer can be filled without asking the user to
    /// connect by hand.
    private func awaitAgentConnection(_ model: ACPConnectionModel, timeout: Double = 20) async -> Bool {
        if model.isConnected { return true }
        openWindow(id: ACPConnectionView.windowID)
        // The window connects on appear; an already open window needs a nudge.
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard !model.projectPath.isEmpty else { return false }
        if !model.isConnected, model.status == .idle { model.retry() }
        var waited: Double = 0.5
        while !model.isConnected, waited < timeout {
            if model.status == .idle, model.errorText != nil { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 0.2
        }
        return model.isConnected
    }

    private func presentAgentConnectionFailure(_ model: ACPConnectionModel) {
        let alert = NSAlert()
        alert.messageText = L("Unable to connect the ACP agent")
        alert.informativeText = model.errorText
            ?? (model.projectPath.isEmpty
                ? L("Choose a project in the main window first.")
                : L("Check that an agent is available, then send the design review again."))
        alert.runModal()
    }

    private func presentNoFreeAgentSession(_ retryHint: String) {
        let alert = NSAlert()
        alert.messageText = L("No free agent session")
        alert.informativeText = retryHint
        alert.runModal()
    }

    /// Routes the review to the conversation that owns the chosen checkout,
    /// starting (and connecting) a new agent session there when none exists.
    private func sendAgentPackage(_ package: PreparedReviewAgentPackage,
                                  directory: WorkspaceDirectoryChoice,
                                  options: ReviewAgentSendOptions) {
        agentPreview = nil
        guard let model = agentSessions.session(for: directory.path, create: true) else {
            presentNoFreeAgentSession(
                L("Close an agent session in the agent window or raise the session limit, then send the design review again."))
            return
        }
        Task { @MainActor in
            guard await awaitAgentConnection(model) else {
                presentAgentConnectionFailure(model)
                return
            }
            await composeReview(package, directory: directory, options: options, model: model)
        }
    }

    private func composeReview(_ package: PreparedReviewAgentPackage,
                               directory: WorkspaceDirectoryChoice,
                               options: ReviewAgentSendOptions,
                               model: ACPConnectionModel) async {
        // The composer is also the answer field while the agent is asking a
        // question/permission. Appending a whole review there would be merged
        // into that answer, so hold it until the user has replied.
        guard model.permissionPrompts.isEmpty else {
            openWindow(id: ACPConnectionView.windowID)
            inspector.status = L("The agent is waiting for your answer; answer the permission card first, then send the review again.")
            return
        }
        if !model.isConnected {
            inspector.status = L("Connecting the ACP agent…")
            guard await awaitAgentConnection(model) else {
                presentAgentConnectionFailure(model)
                return
            }
        }
        // The agent may have been replaced since the preview was built.
        let verify = options.tapCheck || options.verifyAnnotations
        let marker = UUID().uuidString
        if verify {
            guard reviewLoop.pending == nil, !reviewLoop.isVerifying, !model.isPrompting,
                  model.promptText.isEmpty, model.attachments.isEmpty else {
                inspector.status = L("Finish the pending review, Agent task or draft before sending for verification.")
                return
            }
            guard !options.tapCheck || model.advertisedCommand(prefix: "tap-check") != nil else {
                inspector.status = L("Connect an Agent with /tap-check for this device.")
                return
            }
        }
        let images = model.supportsImages ? package.prompt.images : []
        var text = ReviewAgentPrompt.composerText(package.prompt)
        let reviewWorkspace = WorkspaceDirectoryResolver.canonical(package.review.project) ?? package.review.project
        if directory.path != reviewWorkspace {
            text = L("The agent session is running in %@; the review workspace is %@.",
                     directory.path, reviewWorkspace) + "\n\n" + text
        }
        if images.isEmpty, !package.prompt.images.isEmpty {
            text = L("The agent did not advertise inline image support; all images are in images/ next to review.md.")
                + "\n\n" + text
        }
        // Agent-facing English by design; part of the composed text the
        // marker is derived from, and visible to the agent in the composer.
        // Intermediate files must stay under the checkout's ignored build/
        // folder so the repository root is never littered with dumps and
        // comparison screenshots (the /build ignore rule is standard in the
        // target Android projects).
        text += "\n\nWork rules: keep every intermediate file you create "
            + "(UI dumps, screenshots, comparison images) under the checkout's "
            + "build/adby-tmp/ directory; never create temp folders in the "
            + "repository root."
        if options.tapCheck {
            text += "\n\nAfter the /tap-check run, write check-result.json "
                + "(schemaVersion 1: verdict, gates[{name,state}], redReproduction, "
                + "feedbackZip, evidence, summary, timestamp) into the same folder as review.md."
        }
        if verify { text += "\n\nAdby review ID: \(marker)" }
        let attachments = images.map {
            ACPConnectionModel.Attachment(name: $0.name, kind: .image(data: $0.png, mimeType: "image/png"))
        } + [
            ACPConnectionModel.Attachment(name: "review.md", kind: .file(package.markdownURL)),
            ACPConnectionModel.Attachment(name: "review.json", kind: .file(package.jsonURL))
        ]
        guard let outcome = model.compose(text: text, attachments: attachments) else {
            presentAgentConnectionFailure(model)
            return
        }
        agentSessions.select(directory.path)
        openWindow(id: ACPConnectionView.windowID)
        if !model.permissionPrompts.isEmpty {
            inspector.status = L("The agent is waiting for your approval; the design review is in the composer and can be sent after you answer the permission card.")
        } else {
            inspector.status = outcome.isBusy
                ? L("Agent is busy; the design review is in the composer and can be sent when the current task finishes.")
                : L("Design review placed in the ACP composer: %@ images, %@ files.",
                    max(0, outcome.attachmentsAdded - 2), outcome.attachmentsAdded)
        }
        if outcome.attachmentsSkipped > 0 {
            inspector.status += L(" (%@ attachments were skipped)", outcome.attachmentsSkipped)
        }
        // Follow-up sends preselect this checkout while the review keeps coming back to it.
        Task { @MainActor in _ = await inspector.rememberFixCheckout(directory.path) }
        if verify && outcome.attachmentsSkipped == 0 && model.canSend {
            reviewLoop.stageReviewVerification(
                marker: marker,
                tapCheckCommand: options.tapCheck
                    ? model.advertisedCommand(prefix: "tap-check")?.name : nil,
                verifyAnnotations: options.verifyAnnotations,
                annotationIDs: Set(package.review.pages.flatMap { $0.annotations.map(\.id) }),
                outboxFolder: package.folder.path,
                checkoutPath: directory.path)
            model.sendPrompt()
            inspector.status = L("Review sent. Waiting for the Agent to finish…")
        }
    }

    /// /tap-check outcome: verdict, the three gates and the evidence entry
    /// points. Shown until the next "Send & Verify" run stages.
    private func checkResultPanel(_ result: AgentCheckResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L("Check Result")).font(.system(size: 13, weight: .semibold))
                Text(result.verdict)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(verdictColor(result.verdict))
                Spacer()
                Text(result.fromTranscript
                     ? L("Parsed from the agent's last reply (no valid check-result.json)")
                     : L("Result file: check-result.json written by /tap-check"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            if !result.gates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(result.gates, id: \.name) { gate in
                        HStack(spacing: 6) {
                            Circle().fill(gateDotColor(gate.state)).frame(width: 6, height: 6)
                            Text(gate.name).font(.system(size: 12, design: .monospaced))
                            Text(gateStateLabel(gate.state))
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
            }
            if let red = result.redReproduced {
                Text("\(L("RED reproduction")): \(red ? L("Succeeded") : L("Failed"))")
                    .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
            if let summary = result.summary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let zip = result.feedbackZip, let folder = reviewLoop.checkResultFolder {
                let url = folder.appendingPathComponent(zip)
                if FileManager.default.fileExists(atPath: url.path) {
                    Button(L("Open Feedback ZIP")) { NSWorkspace.shared.open(url) }
                        .controlSize(.small)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.separator))
    }

    private func verdictColor(_ verdict: String) -> Color {
        switch verdict {
        case "fixed", "passed": return Theme.success
        case "not_fixed", "failed": return Theme.danger
        default: return Theme.warning
        }
    }

    private func gateDotColor(_ state: AgentCheckResult.GateState) -> Color {
        switch state {
        case .passed: return Theme.success
        case .failed: return Theme.danger
        case .skipped: return Theme.secondaryText
        }
    }

    private func gateStateLabel(_ state: AgentCheckResult.GateState) -> String {
        switch state {
        case .passed: return L("Succeeded")
        case .failed: return L("Failed")
        case .skipped: return L("Skipped")
        }
    }

    /// The manual verification entry: same device alert as before, then the
    /// app-level loop runs the capture. The loop keeps its own re-entrancy and
    /// device guards for the automatic path, which has no user gesture.
    private func runVerifyFixes() {
        guard adby.selectedDeviceReady else {
            let alert = NSAlert()
            alert.messageText = L("Select an online device first")
            alert.informativeText = L("The re-check captures the page currently shown on the device.")
            alert.runModal()
            return
        }
        reviewLoop.runVerification()
    }

    private func applyVerification(_ payload: VerificationPayload, ids: Set<String>) {
        let outcomes = payload.outcomes.filter { ids.contains($0.annotationID) }
        reviewLoop.verification = nil
        Task { @MainActor in
            _ = await inspector.recordVerificationResults(outcomes)
        }
    }

    /// A short follow-up in the same fix conversation; the review text is not
    /// sent again. Follows the review into the checkout it was last fixed in.
    private func sendVerificationMessage(_ payload: VerificationPayload) {
        let text = ReviewVerification.message(payload.outcomes, session: payload.session)
        reviewLoop.verification = nil
        let model: ACPConnectionModel
        if let remembered = payload.session.fixCheckoutPath,
           let target = agentSessions.session(for: remembered, create: true) {
            model = target
        } else if payload.session.fixCheckoutPath != nil {
            presentNoFreeAgentSession(
                L("Close an agent session in the agent window or raise the session limit, then send the re-check summary again."))
            return
        } else {
            model = acp
        }
        Task { @MainActor in
            guard await awaitAgentConnection(model) else {
                presentAgentConnectionFailure(model)
                return
            }
            guard model.permissionPrompts.isEmpty else {
                openWindow(id: ACPConnectionView.windowID)
                inspector.status = L("The agent is waiting for your answer; the re-check summary was not placed in the composer.")
                return
            }
            guard let outcome = model.compose(text: text, attachments: []) else {
                presentAgentConnectionFailure(model)
                return
            }
            openWindow(id: ACPConnectionView.windowID)
            if !model.permissionPrompts.isEmpty {
                inspector.status = L("The agent is waiting for your approval; the re-check summary is in the composer.")
            } else {
                inspector.status = outcome.isBusy
                    ? L("Agent is busy; the re-check summary is in the composer and can be sent when the current task finishes.")
                    : L("Re-check summary placed in the ACP composer")
            }
        }
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
}

private struct AnnotationRow: View {
    @ObservedObject var inspector: PageInspectorModel
    let annotation: DesignReview.Annotation
    let page: DesignReview.Page
    let isCurrentPage: Bool
    let isFirst: Bool
    let isLast: Bool
    var onSendToAgent: (() -> Void)? = nil
    @State private var hovering = false

    private func statusColor(_ status: DesignReview.Status) -> Color {
        switch status {
        case .verified: return Theme.success
        case .fixed: return Theme.accent
        case .pending: return Theme.secondaryText
        case .wontfix: return Theme.secondaryText
        }
    }

    var body: some View {
        let a = annotation
        let focused = inspector.focusedAnnotationID == a.id
        HStack(alignment: .top, spacing: 10) {
            if let thumb = inspector.thumbnail(for: a, page: page) {
                Image(nsImage: thumb).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: 84, height: 64)
                    .background(Theme.canvas)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.separator))
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    PinBadge(number: a.number, severity: a.severity, size: 18)
                    Text("\(a.severity.label) · \(a.category.label)").font(.system(size: 12)).foregroundStyle(a.severity.color)
                    if a.status != .pending {
                        Text(a.status.label).font(.system(size: 11)).foregroundStyle(statusColor(a.status))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(statusColor(a.status).opacity(0.12)))
                    }
                    Text(a.target.displayName).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondaryText)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                }
                if !a.comment.isEmpty {
                    Text(a.comment).font(.system(size: 13)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if let focus = a.focusProperty {
                    Text(L("%@: %@", focus.label, focus.value) + (a.expected.isEmpty ? "" : " → \(a.expected)"))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                } else if !a.expected.isEmpty {
                    Text(L("Expected: %@", a.expected)).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                if !a.agentNote.isEmpty {
                    Text(L("Agent: %@", a.agentNote)).font(.system(size: 12)).foregroundStyle(Theme.accent).lineLimit(2)
                }
                HStack(spacing: 10) {
                    Button(L("Edit")) { inspector.editAnnotation(a.id) }
                    if let onSendToAgent {
                        Button(action: onSendToAgent) { Label(L("Send to Agent"), systemImage: "paperplane") }
                            .help(L("Send only this annotation to the ACP agent"))
                    }
                    Button { inspector.moveAnnotation(a.id, by: -1) } label: { Image(systemName: "arrow.up") }
                        .disabled(isFirst).help(L("Move up"))
                    Button { inspector.moveAnnotation(a.id, by: 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(isLast).help(L("Move down"))
                    Button(L("Delete")) { inspector.deleteAnnotation(a.id) }.foregroundStyle(Theme.danger)
                    Spacer(minLength: 0)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .opacity(hovering || focused ? 1 : 0)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(focused ? Theme.accent.opacity(0.10) : Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(focused ? Theme.accent.opacity(0.6) : Theme.separator))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { inspector.editAnnotation(a.id) }
        .onTapGesture {
            if isCurrentPage { inspector.selectNode(for: a) } else { inspector.focusedAnnotationID = a.id }
        }
        .help(isCurrentPage ? L("Click to select on the screenshot; double-click to edit") : L("Double-click to edit; this page is not the current screenshot"))
    }

}
#endif
