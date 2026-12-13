#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Sheet payload wrappers so `.sheet(item:)` can present async results.
struct AgentPreviewPayload: Identifiable {
    let id = UUID()
    var package: PreparedReviewAgentPackage
    var directoryContext: WorkspaceDirectoryContext
}

struct VerificationPayload: Identifiable {
    let id = UUID()
    var outcomes: [ReviewVerification.Outcome]
    var session: DesignReview.Session
}

struct ReviewAgentSendOptions: Equatable {
    var tapCheck: Bool
    var verifyAnnotations: Bool
}

/// Confirm what leaves the app before it is placed in the agent composer.
struct ReviewAgentPreviewSheet: View {
    @EnvironmentObject private var acp: ACPConnectionModel
    @EnvironmentObject private var agentSessions: AgentSessionStore
    let package: PreparedReviewAgentPackage
    let directoryContext: WorkspaceDirectoryContext
    let tapCheckCommand: String?
    let onCancel: () -> Void
    let onSend: (WorkspaceDirectoryChoice, ReviewAgentSendOptions) -> Void

    @State private var showMarkdown = false
    @State private var selectedDirectoryID: String
    @State private var runTapCheck = true
    @State private var verifyAnnotations = true

    init(package: PreparedReviewAgentPackage,
         directoryContext: WorkspaceDirectoryContext,
         tapCheckCommand: String?,
         onCancel: @escaping () -> Void,
         onSend: @escaping (WorkspaceDirectoryChoice, ReviewAgentSendOptions) -> Void) {
        self.package = package
        self.directoryContext = directoryContext
        self.tapCheckCommand = tapCheckCommand
        self.onCancel = onCancel
        self.onSend = onSend
        _selectedDirectoryID = State(initialValue: directoryContext.defaultChoiceID
            ?? directoryContext.choices.first?.id ?? "")
    }

    private var selectedChoice: WorkspaceDirectoryChoice? {
        directoryContext.choices.first { $0.id == selectedDirectoryID }
    }

    /// The conversation that already owns the selected checkout, if any.
    private var selectedModel: ACPConnectionModel? {
        selectedChoice.flatMap { agentSessions.session(for: $0.path, create: false) }
    }

    private var resolvedTapCheckCommand: String? {
        selectedModel?.advertisedCommand(prefix: "tap-check")?.name
            ?? tapCheckCommand
            ?? acp.advertisedCommand(prefix: "tap-check")?.name
    }

    private var canSendToComposer: Bool {
        selectedModel?.permissionPrompts.isEmpty ?? true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "paperplane.fill").foregroundStyle(Theme.accent)
                Text(package.isSingleAnnotation ? L("Send Annotation to Agent") : L("Send Design Review to Agent"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            Text(package.review.displayTitle)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
            summary
            if directoryContext.isAmbiguous { directoryPicker }
            if !package.prompt.images.isEmpty { images }
            if !acp.supportsImages, acp.isConnected {
                Text(L("The agent did not advertise inline image support; annotation images are linked from the outbox instead."))
                    .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if package.prompt.skippedImageCount > 0 {
                Text(L("%@ images were left out of the inline budget; the agent can still open them from images/ next to review.md.",
                       package.prompt.skippedImageCount))
                    .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup(L("Prompt (Markdown)"), isExpanded: $showMarkdown) {
                ScrollView {
                    Text(ReviewAgentPrompt.composerText(package.prompt))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
                .frame(height: 160)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
            }
            .font(.system(size: 12))
            warning
            automationOptions
            statusLine
            HStack {
                Button(L("Cancel")) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button((runTapCheck && resolvedTapCheckCommand != nil) || verifyAnnotations ? L("Send & Verify") : L("Send to Composer")) {
                    if let selectedChoice {
                        onSend(selectedChoice, ReviewAgentSendOptions(
                            tapCheck: runTapCheck && resolvedTapCheckCommand != nil,
                            verifyAnnotations: verifyAnnotations
                        ))
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSendToComposer)
            }
        }
        .padding(16)
        .frame(width: 560)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(L("%@ pages · %@ annotations", package.pageCount, package.annotationCount),
                  systemImage: "rectangle.on.rectangle")
            Label(L("%@ inline images · %@ · %@ files in the outbox",
                    package.prompt.images.count,
                    ByteCountFormatter.string(fromByteCount: Int64(package.imageBytes), countStyle: .file),
                    URL(fileURLWithPath: package.folder.path).lastPathComponent),
                  systemImage: "photo.on.rectangle")
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.secondaryText)
    }

    private var directoryPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(L("Agent working directory"), selection: $selectedDirectoryID) {
                ForEach(directoryContext.choices) { choice in
                    Text(choice.title).tag(choice.id)
                }
            }
            .help(selectedChoice?.path ?? "")
            Text(selectedModel == nil
                 ? L("Starts a new agent conversation in %@.", selectedChoice?.path ?? "")
                 : L("Continues the existing agent conversation for this checkout."))
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
    }

    private var images: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(package.prompt.images, id: \.name) { image in
                    VStack(spacing: 3) {
                        if let nsImage = NSImage(data: image.png) {
                            Image(nsImage: nsImage).resizable().interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 96, height: 72)
                                .background(Theme.canvas)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.separator))
                        }
                        Text(image.name).font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 96)
    }

    private var warning: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text(L("The Markdown, screenshots and measured values will be sent to the selected agent and may be processed by its AI service. Screenshots can contain chat messages, accounts, phone numbers and more."))
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(Theme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
    }

    private var automationOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("After the agent finishes")).font(.system(size: 12, weight: .medium))
            if let command = resolvedTapCheckCommand {
                Toggle(L("Run /%@ to verify the fixes", command), isOn: $runTapCheck)
            } else {
                Text(L("The /tap-check skill is not advertised by this agent."))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            Toggle(L("Capture the current page and verify annotations"), isOn: $verifyAnnotations)
        }
        .font(.system(size: 12))
        .padding(8)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6))
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            Circle().fill(statusColor)
                .frame(width: 7, height: 7)
            Text(statusText)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusColor: Color {
        guard let model = selectedModel else { return Theme.secondaryText }
        return model.isConnected ? Theme.success : (model.status.isBusy ? Theme.warning : Theme.secondaryText)
    }

    private var statusText: String {
        guard let model = selectedModel else {
            return L("The agent is not connected; it starts automatically when you send.")
        }
        if !model.isConnected {
            return model.status.isBusy
                ? L("Starting the ACP agent…")
                : L("The agent is not connected; it starts automatically when you send.")
        }
        if !model.permissionPrompts.isEmpty {
            return L("The agent is waiting for your approval; answer the permission card in the agent window first.")
        }
        if model.isPrompting {
            return L("Agent is running another task; the review is placed in the composer and can be sent when it finishes.")
        }
        if (runTapCheck && resolvedTapCheckCommand != nil) || verifyAnnotations {
            return L("Send & Verify sends the review immediately and starts verification after the fix.")
        }
        return L("The review is placed in the composer; press ⌘↩ there to send it.")
    }
}

// MARK: - Verification

struct ReviewVerificationSheet: View {
    @ObservedObject var inspector: PageInspectorModel
    let payload: VerificationPayload
    let onCancel: () -> Void
    let onApply: (Set<String>) -> Void
    let onSend: () -> Void

    @State private var selected: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.accent)
                Text(L("Verify Fixes")).font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(counts).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
            Text(L("Compared against the page captured just now. Only measurable acceptance values are checked automatically; region and visual issues need a screenshot comparison."))
                .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(payload.outcomes) { outcome in
                        row(outcome)
                    }
                }
            }
            .frame(maxHeight: 330)
            HStack {
                Button(L("Close")) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Send Results to Agent")) { onSend() }
                    .disabled(payload.outcomes.isEmpty)
                    .help(L("Places a short re-check summary in the agent composer; the original review text is not sent again"))
                Button(L("Apply Verification")) { onApply(selected) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 620)
        .onAppear {
            selected = Set(payload.outcomes.filter { $0.verdict == .passed }.map(\.annotationID))
        }
    }

    private var counts: String {
        let passed = payload.outcomes.filter { $0.verdict == .passed }.count
        let failed = payload.outcomes.filter { $0.verdict == .failed }.count
        let notFound = payload.outcomes.filter { $0.verdict == .notFound }.count
        let manual = payload.outcomes.filter { $0.verdict == .manual }.count
        return L("%@ passed · %@ failed · %@ not found · %@ manual", passed, failed, notFound, manual)
    }

    private func row(_ outcome: ReviewVerification.Outcome) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let bounds = outcome.matchedBounds, let crop = inspector.liveCrop(for: bounds) {
                Image(nsImage: crop).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: 84, height: 64)
                    .background(Theme.canvas)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.separator))
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("#\(outcome.number)").font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Text(label(outcome.verdict).text)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(label(outcome.verdict).color)
                    if !outcome.propertyLabel.isEmpty {
                        Text(outcome.propertyLabel).font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 4)
                }
                Text(outcome.detail)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                if !outcome.expected.isEmpty && outcome.verdict != .manual {
                    Text(L("Expected: %@", outcome.expected))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondaryText)
                }
            }
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(
                get: { selected.contains(outcome.annotationID) },
                set: { if $0 { selected.insert(outcome.annotationID) } else { selected.remove(outcome.annotationID) } }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.separator))
    }

    private func label(_ verdict: ReviewVerification.Verdict) -> (text: String, color: Color) {
        switch verdict {
        case .passed: return (L("Passed"), Theme.success)
        case .failed: return (L("Still failing"), Theme.danger)
        case .notFound: return (L("Not found"), Theme.warning)
        case .manual: return (L("Manual"), Theme.secondaryText)
        }
    }
}
#endif
