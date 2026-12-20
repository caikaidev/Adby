#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AdbyAgentKit
import AdbyCore

/// Minimal agent console: pick the acp.json entry, the window connects by
/// itself, and the conversation renders as a turn-based reading workbench.
struct ACPConnectionView: View {
    static let windowID = "acp-connection"

    @EnvironmentObject private var language: LanguageSettings
    @EnvironmentObject private var acp: ACPConnectionModel
    @EnvironmentObject private var reviewLoop: ReviewAgentLoopCoordinator
    @State private var showModels = false
    @State private var showSessions = false
    @State private var isDropTargeted = false
    @State private var slashSelection = 0
    @State private var slashDismissed = false
    @State private var wheelMonitor = SlashWheelMonitor()
    /// Stream (Rune-style, default) or turn-by-turn reading.
    @AppStorage("adby.acp.transcriptDisplay") private var transcriptDisplay =
        ACPTranscriptDisplayMode.stream.rawValue

    var body: some View {
        HStack(spacing: 0) {
            if showSessions { sessionSidebar.frame(width: 240); Divider() }
            VStack(spacing: 0) {
                header
                Divider()
                if let error = acp.errorText { errorBanner(error) }
                if !acp.permissionPrompts.isEmpty { permissionStack }
                TurnWorkbench()
                bottomBar
            }
        }
        .frame(minWidth: 720, minHeight: 560)
        .background(Theme.canvas)
        .font(AppFont.body)
        .id(language.language)
        // Attaching to the main project is the session store's job (per
        // checkout); this view only renders the conversation it is given.
        .background {
            AgentKeyMonitor(
                onShiftTab: { acp.cycleMode() },
                onReturn: { handleReturnKey() },
                onTab: { acceptSlash() },
                onUp: { moveSlash(-1) },
                onDown: { moveSlash(1) },
                onEscape: { dismissSlash() }
            )
            .frame(width: 0, height: 0)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    showSessions.toggle()
                    if showSessions { acp.loadSessions() }
                } label: {
                    Image(systemName: "sidebar.leading")
                }
                .buttonStyle(.borderless)
                .help(L("Session History…"))
                .accessibilityLabel(L("Session History…"))
                agentPicker
                Spacer(minLength: 8)
                if canCheckThisChange { checkThisChangeButton }
                statusPill
                menu
            }
            HStack(spacing: 6) {
                Image(systemName: acp.isSessionOutsideProject ? "folder.badge.questionmark" : "folder")
                Text(acp.sessionTitle ?? acp.sessionName)
                    .help(acp.sessionPath)
                if acp.isSessionOutsideProject {
                    Text(L("· agent session outside the selected project"))
                        .foregroundStyle(Theme.warning)
                        .help(acp.projectPath)
                }
                if let message = acp.registryMessage {
                    Text("· " + message).foregroundStyle(Theme.warning)
                }
                Spacer()
                if acp.protocolVersion > 0 {
                    Text(L("ACP v%@", String(acp.protocolVersion)))
                } else if let auth = acp.authMethod {
                    Text(auth)
                }
            }
            .font(AppFont.caption)
            .foregroundStyle(Theme.secondaryText)
            .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// "Check what you just changed" is only meaningful with a finished prompt
    /// behind it: the button appears after the agent completes a run cleanly,
    /// and hides again while the next one is in flight.
    private var canCheckThisChange: Bool {
        acp.isConnected && acp.completedPromptCount > 0
            && !acp.isPrompting && !acp.isCancelling
            && acp.lastPromptStopReason != "cancelled"
    }

    private var checkThisChangeButton: some View {
        Button {
            Task { await reviewLoop.checkThisChange(in: acp) }
        } label: {
            Label(L("Check This Change"), systemImage: "checkmark.seal")
        }
        .controlSize(.small)
        .disabled(reviewLoop.isCheckingChange)
        .help(L("Ask the agent to verify the uncommitted changes in the session directory"))
    }

    @ViewBuilder private var agentPicker: some View {
        if acp.agents.isEmpty {
            Text(acp.displayName).font(AppFont.headline)
        } else {
            Picker(L("Agent"), selection: Binding(
                get: { acp.selectedAgentName ?? "" },
                set: { acp.selectAgent($0) }
            )) {
                ForEach(acp.agents) { agent in
                    Text(agent.isLaunchable ? agent.name : "\(agent.name) · \(L("Host-managed"))")
                        .tag(agent.name)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minWidth: 140, maxWidth: 260)
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle().fill(statusColor).frame(width: 7, height: 7)
            Text(acp.statusText).font(AppFont.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(statusColor.opacity(0.14)))
    }

    private var statusColor: Color {
        switch acp.status {
        case .connected: return Theme.success
        case .connecting: return Theme.warning
        case .idle: return Theme.secondaryText
        }
    }

    private var transcriptMode: ACPTranscriptDisplayMode {
        ACPTranscriptDisplayMode(rawValue: transcriptDisplay) ?? .stream
    }

    private var menu: some View {
        Menu {
            Button(
                transcriptMode == .stream
                    ? L("Use Turn Reading View")
                    : L("Use Stream View")
            ) {
                transcriptDisplay = transcriptMode.opposite.rawValue
            }
            Divider()
            Toggle(L("Resume Last Session on Launch"), isOn: $acp.restoreLastSession)
            if acp.hasSavedSession && !acp.restoreLastSession {
                Button(L("Resume Last Session")) { acp.resumeSavedSession() }
                    .disabled(acp.status.isBusy)
            }
            Divider()
            Button(L("Import acp.json…")) { chooseRegistryFile() }
            if acp.permissionRuleCount > 0 {
                Button(L("Clear Permission Rules (%@)", String(acp.permissionRuleCount))) {
                    acp.clearPermissionRules()
                }
            }
            Button(L("Reconnect")) { acp.retry() }
                .disabled(acp.status.isBusy)
            if acp.isConnected {
                Button(L("Fork Session")) { acp.forkCurrentSession() }
                    .disabled(acp.isPrompting)
                Divider()
                Button(L("Disconnect")) { acp.disconnect() }
            }
            if acp.canLogin {
                Divider()
                Button(L("Sign In…")) { acp.startLogin() }
                    .disabled(acp.isLoggingIn)
            }
            if let preferred = acp.preferredModel {
                Divider()
                Text(L("Configured model: %@", preferred))
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Agent configuration"))
        .accessibilityLabel(L("Agent configuration"))
    }

    private func configMenu(_ option: ACPSessionConfigOption) -> some View {
        Menu {
            ForEach(option.choices) { choice in
                Button {
                    acp.select(configId: option.id, value: choice.value)
                } label: {
                    if choice.value == option.currentValue {
                        Label(choice.name, systemImage: "checkmark")
                    } else {
                        Text(choice.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(option.choices.first { $0.value == option.currentValue }?.name
                    ?? option.currentValue
                    ?? option.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(Theme.secondaryText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(option.name)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.danger)
            VStack(alignment: .leading, spacing: 3) {
                Text(message)
                    .font(AppFont.caption)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = acp.errorDetail, !detail.isEmpty {
                    Text(detail)
                        .font(AppFont.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .help(detail)
                }
            }
            Spacer(minLength: 8)
            if acp.canRetryLastPrompt {
                Button(L("Retry Last Prompt")) {
                    acp.retryLastPrompt()
                }
                .disabled(!acp.isConnected || acp.isPrompting || acp.isCancelling)
            }
            if acp.canLogin, !acp.isConnected {
                Button {
                    acp.startLogin()
                } label: {
                    if acp.isLoggingIn {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(L("Sign In"))
                    }
                }
                .disabled(acp.isLoggingIn || acp.status.isBusy)
                .help(L("Finish the agent's login in a terminal, then reconnect automatically"))
            }
            if !acp.isConnected {
                Button(L("Retry")) { acp.retry() }
                    .disabled(acp.status.isBusy)
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(acp.errorCopyText, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help(L("Copy error details"))
            .accessibilityLabel(L("Copy error details"))
            Button {
                acp.dismissError()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help(L("Dismiss"))
            .accessibilityLabel(L("Dismiss"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.danger.opacity(0.10))
    }

    // MARK: - Permission

    private var permissionStack: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(acp.permissionPrompts) { prompt in
                permissionCard(prompt)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.warning.opacity(0.06))
    }

    private func permissionCard(_ prompt: ACPConnectionModel.PermissionPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(Theme.warning)
                Text(L("The agent requests permission"))
                    .font(AppFont.headline)
                Spacer()
                Text(prompt.kind.isEmpty ? prompt.title : "\(prompt.title) · \(prompt.kind)")
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            if let command = prompt.command, !command.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(command)
                        .font(AppFont.mono)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 54)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.canvas))
            }
            ForEach(Array(prompt.details.enumerated()), id: \.offset) { _, detail in
                ToolDetailBlock(detail: detail)
            }
            HStack(spacing: 8) {
                Spacer()
                ForEach(prompt.options, id: \.optionId) { option in
                    permissionButton(prompt, option)
                }
                if prompt.options.isEmpty {
                    Button(L("Reject")) {
                        acp.resolvePermission(prompt, optionId: nil, remember: false)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.warning.opacity(0.55), lineWidth: 1))
    }

    @ViewBuilder private func permissionButton(
        _ prompt: ACPConnectionModel.PermissionPrompt,
        _ option: ACPPermissionOption
    ) -> some View {
        switch option.kind {
        case ACPPermissionOption.allowAlways:
            Button(L("Always Allow")) {
                acp.resolvePermission(prompt, optionId: option.optionId, remember: true)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
        case ACPPermissionOption.allowOnce:
            Button(L("Allow Once")) {
                acp.resolvePermission(prompt, optionId: option.optionId, remember: false)
            }
            .buttonStyle(.bordered)
        default:
            Button(L("Reject")) {
                acp.resolvePermission(prompt, optionId: option.optionId, remember: false)
            }
            .buttonStyle(.bordered)
            .tint(Theme.danger)
        }
    }

    // MARK: - Composer

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if slashPaletteVisible { slashPalette }
            if acp.isConnected, acp.modelOption != nil || acp.modeOption != nil { sessionBar }
            if composerPreviewVisible { composerPreview }
            composer
        }
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.bottom, 14)
        .onChange(of: acp.promptText) { _, _ in
            slashSelection = 0
            slashDismissed = false
        }
    }

    /// Live preview only for the subset we support: lists, headings (ATX and
    /// setext), quotes, code spans/fences, bold, links and dividers.
    private var composerPreviewVisible: Bool {
        let text = acp.promptText
        guard !text.hasPrefix("/"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if text.contains("```") || text.contains("`") || text.contains("**") || text.contains("](") {
            return true
        }
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ")
                || line.hasPrefix("> ") || line.hasPrefix("#") || line.hasPrefix("|") {
                return true
            }
            if line.allSatisfy({ $0 == "=" }) { return true }
        }
        return false
    }

    private var composerPreview: some View {
        ScrollView {
            MarkdownTextView(text: acp.promptText)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 180)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.separator, lineWidth: 1))
    }

    private var sessionBar: some View {
        HStack(spacing: 14) {
            if let option = acp.modelOption { configMenu(option) }
            if let option = acp.modeOption { configMenu(option) }
            Spacer()
            if let usage = acp.usage { Text(usage) }
        }
        .font(AppFont.caption)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !acp.attachments.isEmpty { attachmentStrip }
            HStack(alignment: .bottom, spacing: 8) {
                commandMenu
                AgentTextEditor(text: $acp.promptText, placeholder: composerPlaceholder)
                    .frame(minHeight: 92, maxHeight: 132)

                Button {
                    if acp.isPrompting { acp.cancelPrompt() } else { submit() }
                } label: {
                    if acp.isCancelling {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Theme.danger.opacity(0.55)))
                    } else {
                        Image(systemName: acp.isPrompting ? "stop.fill" : "arrow.up")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(sendColor))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
                .disabled(acp.isCancelling || (!acp.isPrompting && !acp.canSend))
                .help(acp.isCancelling
                    ? L("Cancelling…")
                    : acp.isPrompting ? L("Cancel") : L("Send"))
                .accessibilityLabel(acp.isCancelling
                    ? L("Cancelling…")
                    : acp.isPrompting ? L("Cancel") : L("Send"))
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.surface))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(isDropTargeted ? Theme.accent : Theme.separator, lineWidth: isDropTargeted ? 1.5 : 1)
        )
        .onPasteCommand(of: [.image, .fileURL]) { acp.ingest($0) }
        .onDrop(of: [.image, .fileURL], isTargeted: $isDropTargeted) { providers in
            acp.ingest(providers)
            return true
        }
        .popover(isPresented: $showModels, arrowEdge: .top) { modelChoices }
    }

    private var composerPlaceholder: String {
        acp.projectPath.isEmpty
            ? L("Choose a project in the main window first.")
            : acp.isConnected
                ? L("Ask the agent to build, install, inspect or explain…")
                : L("Connect an agent to start a session.")
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(acp.attachments) { attachment in
                    attachmentChip(attachment)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxHeight: 42)
    }

    private func attachmentChip(_ attachment: ACPConnectionModel.Attachment) -> some View {
        HStack(spacing: 6) {
            if let image = attachment.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: "doc")
                    .frame(width: 28, height: 28)
                    .foregroundStyle(Theme.secondaryText)
            }
            Text(attachment.name)
                .font(AppFont.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 150, alignment: .leading)
            Button {
                acp.removeAttachment(attachment.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .help(L("Delete"))
            .accessibilityLabel(L("Delete"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel))
    }

    private var commandMenu: some View {
        Menu {
            Button(L("Attach File…")) { attachFiles() }
            Divider()
            Button(L("New Session")) { acp.newSession() }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button(L("Fork Session")) { acp.forkCurrentSession() }
                .disabled(acp.isPrompting || !acp.isConnected)
            Button(L("Choose Model…")) { showModels = true }
                .disabled(acp.modelOption == nil)
            Button(L("Session History…")) { showSessions = true; acp.loadSessions() }
            Divider()
            Button(L("Disconnect and Close")) { exitWindow() }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("Commands: /new, /model, /mode, /sessions, /exit"))
        .accessibilityLabel(L("Commands: /new, /model, /mode, /sessions, /exit"))
    }

    private func attachFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls { acp.addFile(url) }
        }
    }

    // MARK: - Slash palette

    private var clientSlashCommands: [SlashCommand] {
        [
            SlashCommand(id: "/new", summary: L("Start a new session")),
            SlashCommand(id: "/fork", summary: L("Fork this session")),
            SlashCommand(id: "/model", summary: L("Switch model")),
            SlashCommand(id: "/mode", summary: L("Cycle session mode")),
            SlashCommand(id: "/sessions", summary: L("Browse session history")),
            SlashCommand(id: "/exit", summary: L("Disconnect and close")),
            SlashCommand(id: "/help", summary: L("List commands"))
        ]
    }

    private var advertisedSlashCommands: [SlashCommand] {
        let known = Set(clientSlashCommands.map(\.id))
        return acp.availableCommands.compactMap { command -> SlashCommand? in
            let id = "/" + command.name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !known.contains(id) else { return nil }
            return SlashCommand(id: id, summary: command.description)
        }
    }

    private var slashMatches: [SlashCommand] {
        SlashPaletteFilter.matches(text: acp.promptText,
                                   client: clientSlashCommands,
                                   advertised: advertisedSlashCommands)
    }

    private var slashPaletteVisible: Bool {
        !slashDismissed && !slashMatches.isEmpty
    }

    private var slashPalette: some View {
        let matches = slashMatches
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, command in
                Button {
                    activateSlash(at: index)
                } label: {
                    HStack(spacing: 10) {
                        Text(command.id)
                            .font(AppFont.mono)
                            .foregroundStyle(Theme.text)
                        Text(command.summary)
                            .font(AppFont.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(index == min(slashSelection, matches.count - 1) ? Theme.accent.opacity(0.14) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering { slashSelection = index }
                }
            }
            if acp.promptText == "/", !acp.availableCommands.isEmpty {
                Text(L("Type to search %@ agent commands", String(acp.availableCommands.count)))
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.panel.opacity(0.6))
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.separator, lineWidth: 1))
        .background(PaletteAnchorView { view in
            wheelMonitor.view = view
        })
        .onAppear {
            wheelMonitor.onStep = { delta in _ = moveSlash(delta) }
            wheelMonitor.install()
        }
        .onDisappear { wheelMonitor.uninstall() }
    }

    @discardableResult
    private func moveSlash(_ delta: Int) -> Bool {
        let matches = slashMatches
        guard slashPaletteVisible, !matches.isEmpty else { return false }
        slashSelection = (slashSelection + delta + matches.count) % matches.count
        return true
    }

    @discardableResult
    private func acceptSlash() -> Bool {
        guard slashPaletteVisible else { return false }
        activateSlash(at: slashSelection)
        return true
    }

    @discardableResult
    private func dismissSlash() -> Bool {
        guard slashPaletteVisible else { return false }
        slashDismissed = true
        return true
    }

    private func activateSlash(at index: Int) {
        let matches = slashMatches
        guard matches.indices.contains(index) else { return }
        acp.promptText = ""
        slashDismissed = true
        run(command: matches[index].id, argument: "")
    }

    // MARK: - Submit

    private func handleReturnKey() -> Bool {
        guard acp.permissionPrompts.isEmpty else { return false }
        submit()
        return true
    }

    private func submit() {
        guard !acp.isCancelling else { return }
        if slashPaletteVisible {
            activateSlash(at: slashSelection)
            return
        }
        let text = acp.promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.hasPrefix("/") else {
            acp.sendPrompt()
            return
        }
        acp.promptText = ""
        let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        run(
            command: parts.first?.lowercased() ?? "",
            argument: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        )
    }

    private func run(command: String, argument: String) {
        switch command {
        case "/new":
            acp.newSession()
        case "/fork":
            acp.forkCurrentSession()
        case "/exit", "/quit":
            exitWindow()
        case "/model":
            if argument.isEmpty {
                if acp.modelOption == nil {
                    acp.appendNotice(L("This agent did not advertise models."))
                } else {
                    showModels = true
                }
            } else if !acp.selectModel(matching: argument) {
                acp.appendNotice(L("Unknown model: %@", argument))
            }
        case "/mode":
            acp.cycleMode()
        case "/sessions":
            acp.loadSessions()
            showSessions = true
        case "/help":
            let builtIn = ["/new", "/fork", "/model", "/mode", "/sessions", "/exit"]
            let advertised = acp.availableCommands.prefix(8).map { "/" + $0.name }
            let more = acp.availableCommands.count - advertised.count
            var text = (builtIn + advertised).joined(separator: ", ")
            if more > 0 { text += L(" and %@ more (type / to filter)", String(more)) }
            acp.appendNotice(text)
        default:
            let name = command.hasPrefix("/") ? String(command.dropFirst()) : command
            if acp.availableCommands.contains(where: { $0.name == name }) {
                acp.promptText = argument.isEmpty ? command : command + " " + argument
                acp.sendPrompt()
            } else {
                acp.appendNotice(L("Unknown command: %@", command))
            }
        }
    }

    private func exitWindow() {
        acp.disconnect()
        NSApp.keyWindow?.close()
    }

    @ViewBuilder private var modelChoices: some View {
        if let option = acp.modelOption {
            VStack(alignment: .leading, spacing: 0) {
                Text(L("Choose Model…")).font(AppFont.headline).padding(12)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(option.choices) { choice in
                            Button {
                                acp.select(configId: option.id, value: choice.value)
                                showModels = false
                            } label: {
                                HStack {
                                    Text(choice.name)
                                    Spacer()
                                    if choice.value == option.currentValue {
                                        Image(systemName: "checkmark")
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
            .frame(width: 300)
        }
    }

    // MARK: - Session sidebar

    private var groupedSessions: [(cwd: String, sessions: [ACPSessionSummary])] {
        Dictionary(grouping: acp.sessions, by: \.cwd)
            .map { (cwd: $0.key, sessions: $0.value) }
            .sorted { $0.cwd.localizedStandardCompare($1.cwd) == .orderedAscending }
    }

    private var sessionSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L("Sessions")).font(AppFont.headline)
                Spacer()
                if acp.isLoadingSessions { ProgressView().controlSize(.small) }
                Button {
                    acp.loadSessions()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help(L("Refresh"))
                .accessibilityLabel(L("Refresh"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Button {
                acp.newSession()
            } label: {
                Label(L("New Session"), systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

            if acp.sessions.isEmpty && !acp.isLoadingSessions {
                Text(L("No sessions yet."))
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                    ForEach(groupedSessions, id: \.cwd) { group in
                        Section {
                            ForEach(group.sessions) { session in
                                sessionRow(session)
                            }
                        } header: {
                            Text(URL(fileURLWithPath: group.cwd).lastPathComponent)
                                .font(AppFont.caption)
                                .foregroundStyle(Theme.secondaryText)
                                .lineLimit(1)
                                .help(group.cwd)
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.surface.opacity(0.5))
    }

    private func sessionRow(_ session: ACPSessionSummary) -> some View {
        Button {
            acp.openSession(session.sessionId)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(session.title ?? session.sessionId)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 2)
                    if session.sessionId == acp.sessionId {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Theme.accent)
                    }
                }
                Text(relativeSessionDate(session.updatedAt))
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(session.sessionId == acp.sessionId ? Theme.accent.opacity(0.10) : .clear)
        }
        .buttonStyle(.plain)
        .disabled(acp.isPrompting)
        .contextMenu {
            Button(L("Fork Session")) {
                acp.forkSession(session.sessionId)
            }
            .disabled(acp.isPrompting)
        }
    }

    private func relativeSessionDate(_ value: String?) -> String {
        guard let value, let date = SessionDate.parse(value) else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    @ViewBuilder private var sessionChoices: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("Session History…")).font(AppFont.headline)
                Spacer()
                if acp.isLoadingSessions { ProgressView().controlSize(.small) }
            }
            .padding(12)
            Divider()
            if acp.sessions.isEmpty && !acp.isLoadingSessions {
                Text(L("No sessions yet."))
                    .font(AppFont.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(12)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(acp.sessions) { session in
                        Button {
                            acp.openSession(session.sessionId)
                            showSessions = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.title ?? session.sessionId)
                                        .lineLimit(1)
                                    Text(session.updatedAt ?? session.sessionId)
                                        .font(AppFont.caption)
                                        .foregroundStyle(Theme.secondaryText)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if session.sessionId == acp.sessionId {
                                    Image(systemName: "checkmark")
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 320)
            Divider()
            Button(L("New Session")) {
                acp.newSession()
                showSessions = false
            }
            .padding(10)
        }
        .frame(width: 380)
    }

    private var sendColor: Color {
        if acp.isPrompting { return Theme.danger }
        return acp.canSend ? Theme.accent : Theme.secondaryText.opacity(0.35)
    }

    // MARK: - Pickers

    private func chooseRegistryFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".android/studio/agent")
        if panel.runModal() == .OK, let url = panel.url {
            acp.importRegistry(url)
        }
    }
}

struct SlashCommand: Identifiable {
    let id: String
    let summary: String
}

/// Pure palette matcher shared with the unit tests.
enum SlashPaletteFilter {
    static func matches(
        text: String,
        client: [SlashCommand],
        advertised: [SlashCommand],
        limit: Int = 12
    ) -> [SlashCommand] {
        guard text.hasPrefix("/"), !text.contains(" "), !text.contains("\n") else { return [] }
        // A bare "/" is the entry point: show only the small client command set.
        // Agent-provided commands appear once the user types a filter, and the
        // palette stays bounded.
        guard text.count > 1 else { return client }
        let prefix = text.lowercased()
        let matched = (client + advertised).filter { $0.id.lowercased().hasPrefix(prefix) }
        return Array(matched.prefix(limit))
    }
}

/// SwiftUI's hidden-button shortcut loses to the text field's focus handling for
/// Tab, so consume Shift+Tab with a local key monitor before AppKit moves focus.
private struct AgentKeyMonitor: NSViewRepresentable {
    let onShiftTab: () -> Void
    let onReturn: () -> Bool
    let onTab: () -> Bool
    let onUp: () -> Bool
    let onDown: () -> Bool
    let onEscape: () -> Bool

    func makeNSView(context: Context) -> KeyMonitorView {
        let view = KeyMonitorView()
        configure(view)
        return view
    }

    func updateNSView(_ view: KeyMonitorView, context: Context) {
        configure(view)
    }

    private func configure(_ view: KeyMonitorView) {
        view.onShiftTab = onShiftTab
        view.onReturn = onReturn
        view.onTab = onTab
        view.onUp = onUp
        view.onDown = onDown
        view.onEscape = onEscape
    }
}

private final class KeyMonitorView: NSView {
    var onShiftTab: (() -> Void)?
    var onReturn: (() -> Bool)?
    var onTab: (() -> Bool)?
    var onUp: (() -> Bool)?
    var onDown: (() -> Bool)?
    var onEscape: (() -> Bool)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if monitor != nil, window == nil {
            NSEvent.removeMonitor(monitor!)
            monitor = nil
        }
        guard monitor == nil, window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            let flags = event.modifierFlags
            let commandLike = flags.contains(.command) || flags.contains(.option) || flags.contains(.control)
            switch event.keyCode {
            case 48: // Tab
                guard !commandLike else { return event }
                if flags.contains(.shift) {
                    self.onShiftTab?()
                    return nil
                }
                return self.onTab?() == true ? nil : event
            case 36, 76: // Return, keypad Enter
                guard !flags.contains(.shift), !commandLike,
                      let textView = window.firstResponder as? NSTextView,
                      !textView.hasMarkedText() else { return event }
                return self.onReturn?() == true ? nil : event
            case 126: // Up
                return self.onUp?() == true ? nil : event
            case 125: // Down
                return self.onDown?() == true ? nil : event
            case 53: // Escape
                return self.onEscape?() == true ? nil : event
            default:
                return event
            }
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// Background anchor that exposes the palette's NSView so the scroll monitor
/// can test whether the pointer is inside the popup.
private struct PaletteAnchorView: NSViewRepresentable {
    var onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(view) }
    }
}

/// Turns wheel/trackpad scrolling over the slash palette into previous/next
/// selection, mirroring keyboard up/down. Events outside the palette pass
/// through to the transcript.
private final class SlashWheelMonitor {
    var view: NSView?
    var onStep: ((Int) -> Void)?
    private var token: Any?

    func install() {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let view = self.view, let window = view.window,
                  event.window === window else { return event }
            let rect = view.convert(view.bounds, to: nil)
            guard rect.contains(event.locationInWindow) else { return event }
            let delta = event.scrollingDeltaY
            guard delta != 0 else { return event }
            self.onStep?(delta < 0 ? 1 : -1)
            return nil
        }
    }

    func uninstall() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
        view = nil
    }
}

private enum SessionDate {    private static let standard = ISO8601DateFormatter()
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func parse(_ value: String) -> Date? {
        standard.date(from: value) ?? fractional.date(from: value)
    }
}
#endif
