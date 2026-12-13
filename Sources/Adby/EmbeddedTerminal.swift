#if os(macOS)
import AppKit
import SwiftUI
import SwiftTerm
import AdbyCore

/// User-adjustable terminal settings, persisted in UserDefaults so SwiftUI
/// `@AppStorage` and the controller read the same values.
enum TerminalPreferences {
    static let fontChoiceKey = "adby.terminal.fontChoice"
    static let fontSizeKey = "adby.terminal.fontSize"
    static let optionAsMetaKey = "adby.terminal.optionAsMeta"
    static let cursorStyleKey = "adby.terminal.cursorStyle"
    static let builtinPromptKey = "adby.terminal.builtinPrompt"

    static let defaultFontSize = 13.0
    static let fontSizeRange = 9.0...28.0
    static let defaultCursorStyle = CursorStyle.blinkBar
    static let scrollback = 10_000
    static let padding = NSSize(width: 8, height: 4)

    static func normalizedFontSize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFontSize }
        return min(fontSizeRange.upperBound, max(fontSizeRange.lowerBound, value))
    }

    static func fontSize(in defaults: UserDefaults = .standard) -> Double {
        guard defaults.object(forKey: fontSizeKey) != nil else { return defaultFontSize }
        return normalizedFontSize(defaults.double(forKey: fontSizeKey))
    }

    static func fontChoice(in defaults: UserDefaults = .standard) -> TerminalFontChoice {
        defaults.string(forKey: fontChoiceKey).flatMap(TerminalFontChoice.init(rawValue:)) ?? .jetBrainsMono
    }
    static var optionAsMeta: Bool { UserDefaults.standard.object(forKey: optionAsMetaKey) as? Bool ?? true }
    static var cursorStyle: CursorStyle {
        UserDefaults.standard.string(forKey: cursorStyleKey).flatMap { CursorStyle(tagName: $0) } ?? defaultCursorStyle
    }
    static var builtinPrompt: Bool { UserDefaults.standard.object(forKey: builtinPromptKey) as? Bool ?? true }

    /// Prompt themes such as agnoster draw Powerline and Nerd Font icons that
    /// SF Mono lacks, so an installed Nerd Font wins over the system font.
    private static let preferredFontNames = [
        "MapleMono-NF-CN-Regular", "MapleMono-NF-Regular",
        "JetBrainsMonoNFM-Regular", "JetBrainsMonoNerdFontMono-Regular", "JetBrainsMonoNF-Regular",
        "MesloLGSNF-Regular", "MesloLGS-NF-Regular", "MesloLGMNerdFontMono-Regular",
        "FiraCodeNFM-Reg", "FiraCodeNerdFontMono-Regular", "HackNerdFontMono-Regular",
        "SauceCodeProNerdFontMono-Regular",
    ]

    static func font(size: Double, choice: TerminalFontChoice = fontChoice()) -> NSFont {
        let size = normalizedFontSize(size)
        TerminalFonts.register()
        if let name = choice.postScriptName, let font = NSFont(name: name, size: size) {
            return font
        }
        guard choice == .automatic else {
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        for name in preferredFontNames {
            if let font = NSFont(name: name, size: size) { return font }
        }
        let manager = NSFontManager.shared
        for family in manager.availableFontFamilies
        where family.localizedCaseInsensitiveContains("Nerd Font") || family.hasSuffix(" NF") || family.contains(" NF ") {
            if let font = manager.font(withFamily: family, traits: [], weight: 5, size: size), font.isFixedPitch {
                return font
            }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

/// Owns one long-lived shell session. SwiftUI may recreate the representable
/// at any time; the terminal view and its shell must survive that, so the
/// representable only hosts `container` and never owns the terminal.
///
/// SwiftTerm is the only type referenced here; replacing the backend (e.g.
/// with libghostty) should only touch this file.
@MainActor
final class EmbeddedTerminalController: NSObject, ObservableObject, LocalProcessTerminalViewDelegate, TerminalBackend {
    @Published private(set) var state: TerminalState = .idle
    @Published private(set) var title = ""
    @Published private(set) var currentDirectory = ""
    /// Device serial / project baked into the running shell's environment.
    @Published private(set) var launchedSerial = ""
    @Published private(set) var launchedProject = ""
    /// The prompt choice is baked in at launch too; a mismatch means a restart is needed.
    @Published private(set) var launchedBuiltinPrompt = false
    @Published private(set) var preferredBuiltinPrompt = TerminalPreferences.builtinPrompt

    let container = ThemedContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
    private var terminal: LocalProcessTerminalView?
    private var focusPending = false
    /// Natural shell exit only; stop/restart detach the process delegate.
    var onProcessExit: (() -> Void)?
    /// Drive-launched command tabs keep their final screen instead of closing.
    var exitPolicy: TerminalExitPolicy = .closeTab

    private var eventStream: AsyncStream<TerminalEvent>
    private var eventSink: AsyncStream<TerminalEvent>.Continuation

    /// Whether keyboard focus is inside an embedded terminal.
    nonisolated static func isTerminal(_ responder: NSResponder?) -> Bool { responder is LocalProcessTerminalView }

    override init() {
        let (stream, sink) = AsyncStream<TerminalEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        eventStream = stream
        eventSink = sink
        super.init()
        container.onWindowChange = { [weak self] in
            guard let self, self.focusPending else { return }
            self.focus()
        }
        container.onAppearanceChange = { [weak self] in
            guard let self, let terminal = self.terminal else { return }
            self.applyTheme(to: terminal)
        }
        container.canPasteFiles = { [weak self] in self?.isRunning == true }
        container.onPasteFiles = { [weak self] text in
            guard let self, self.isRunning, let terminal = self.terminal else { return }
            terminal.pasteText(text)
            self.focus()
        }
    }

    var hasStarted: Bool { terminal != nil }

    // MARK: TerminalBackend

    var hostView: NSView { container }
    var events: AsyncStream<TerminalEvent> { eventStream }
    var isRunning: Bool { state == .running }
    var pid: pid_t? { isRunning ? terminal?.process.shellPid : nil }
    var hasForegroundJob: Bool { hasRunningJob }

    private func emit(_ event: TerminalEvent) { eventSink.yield(event) }

    /// True while the shell has child processes (a running command, agent or
    /// background job), which a restart would kill.
    var hasRunningJob: Bool {
        guard let terminal, isRunning else { return false }
        let pid = terminal.process.shellPid
        guard pid > 0 else { return false }
        var children = [pid_t](repeating: 0, count: 16)
        return proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.size)) > 0
    }

    func start(directory: String, environment: [String: String], serial: String) {
        do {
            try start(.loginShell(directory: directory, environment: environment, serial: serial))
        } catch {
            DiagnosticLog.shared.error("terminal", "Failed to start the shell: \(error.localizedDescription)")
        }
    }

    func start(_ launch: TerminalLaunch) throws {
        stop()
        let options = TerminalOptions(cursorStyle: TerminalPreferences.cursorStyle,
                                      scrollback: TerminalPreferences.scrollback)
        let view = LocalProcessTerminalView(frame: container.terminalFrame,
                                            font: TerminalPreferences.font(size: TerminalPreferences.fontSize()),
                                            options: options)
        view.processDelegate = self
        view.optionAsMetaKey = TerminalPreferences.optionAsMeta
        applyTheme(to: view)
        container.addSubview(view)
        terminal = view

        var env = launch.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Adby"
        // Launched from Finder there may be no locale; zsh then mangles CJK input.
        if env["LANG"]?.isEmpty ?? true { env["LANG"] = "en_US.UTF-8" }
        let shell = env["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        let shellName = (shell as NSString).lastPathComponent
        var builtinPrompt = false
        if launch.shellIntegration, TerminalPreferences.builtinPrompt, shellName == "zsh" {
            if let dir = AdbyZshPrompt.install() {
                if let userDir = env["ZDOTDIR"] { env["ADBY_USER_ZDOTDIR"] = userDir }
                env["ZDOTDIR"] = dir
                builtinPrompt = true
            }
        }
        let cwd = launch.cwd.isEmpty ? NSHomeDirectory() : launch.cwd
        let executable = launch.argv.first ?? shell
        let args = launch.argv.isEmpty ? ["-l"] : Array(launch.argv.dropFirst())
        let execName = launch.argv.isEmpty ? "-" + shellName : nil

        state = .starting
        let launchResult = view.process.startProcessChecked(
            executable: executable, args: args,
            environment: env.map { "\($0.key)=\($0.value)" },
            execName: execName, currentDirectory: cwd)
        if case .failure(let error) = launchResult {
            // Keep the view so the failure is visible where the shell would be;
            // callers that can report it (the drive layer) also get an error.
            state = .idle
            view.feed(text: "\r\n" + L("Process launch failed: %@ in %@.", "\(error)", cwd) + "\r\n")
            throw TerminalBackendError.launchFailed("\(error)")
        }
        state = .running
        let command = launch.argv.isEmpty ? "\(shellName) -l" : launch.argv.joined(separator: " ")
        DiagnosticLog.shared.info("terminal", "Started \(command) · pid \(view.process.shellPid) · directory \(cwd) · device \(launch.serial.isEmpty ? "none" : launch.serial) · font \(view.font.fontName) · prompt \(builtinPrompt ? "Adby" : "user config")")
        title = launch.argv.isEmpty ? shellName : (executable as NSString).lastPathComponent
        currentDirectory = cwd
        launchedSerial = launch.serial
        launchedProject = launch.cwd
        launchedBuiltinPrompt = builtinPrompt
        preferredBuiltinPrompt = TerminalPreferences.builtinPrompt
        focus()
    }

    func applyPreferences() { applyPreferences(defaults: .standard) }

    /// Applies preferences that take effect without restarting the shell.
    func applyPreferences(defaults: UserDefaults) {
        preferredBuiltinPrompt = TerminalPreferences.builtinPrompt
        guard let terminal else { return }
        let font = TerminalPreferences.font(size: TerminalPreferences.fontSize(in: defaults),
                                            choice: TerminalPreferences.fontChoice(in: defaults))
        if terminal.font != font { terminal.font = font }
        terminal.optionAsMetaKey = TerminalPreferences.optionAsMeta
        terminal.setCursorStyle(TerminalPreferences.cursorStyle)
    }

    private func applyTheme(to view: LocalProcessTerminalView) {
        let appearance = container.effectiveAppearance
        // SwiftTerm converts these to RGB and asynchronously echoes them back.
        // Resolve against our view, not the ambient AppKit drawing context.
        view.nativeForegroundColor = Theme.resolved(Theme.NS.text, for: appearance)
        view.nativeBackgroundColor = Theme.resolved(Theme.NS.surface, for: appearance)
        view.caretColor = Theme.resolved(Theme.NS.accent, for: appearance)
        view.selectedTextBackgroundColor = Theme.resolved(Theme.NS.selection, for: appearance)
        view.installColors(Theme.ansiPalette(dark: Theme.isDark(appearance)).map { rgb in
            SwiftTerm.Color(red: UInt16((rgb >> 16) & 0xFF) * 257, green: UInt16((rgb >> 8) & 0xFF) * 257,
                            blue: UInt16(rgb & 0xFF) * 257)
        })
    }

    func stop() {
        guard let old = terminal else { return }
        old.processDelegate = nil
        // An interactive shell ignores SIGTERM; SIGHUP is what a closed
        // terminal window sends and also reaches the shell's jobs.
        let pid = old.process.shellPid
        if old.process.running, pid > 0 {
            DiagnosticLog.shared.info("terminal", "Stopping terminal session · SIGHUP → pid \(pid)")
            kill(pid, SIGHUP)
        }
        old.removeFromSuperview()
        terminal = nil
        state = .idle
    }

    func send(_ text: String) {
        guard let terminal, isRunning else { return }
        terminal.send(data: ArraySlice(Array(text.utf8)))
        focus()
    }

    /// Updates `ADBY_DEVICE_SERIAL` / `ANDROID_SERIAL` without restarting the
    /// shell. Only an idle shell is touched; a running command keeps the device
    /// it started with and the view bar offers a restart instead.
    @discardableResult
    func applyDeviceSerial(_ serial: String, online: Bool) -> Bool {
        guard let terminal, isRunning, !hasRunningJob else { return false }
        var line = "export ADBY_DEVICE_SERIAL=\(Self.shellQuote(serial));"
        if online && !serial.isEmpty {
            line += " export ANDROID_SERIAL=\(Self.shellQuote(serial));"
        } else {
            line += " unset ANDROID_SERIAL;"
        }
        terminal.send(data: ArraySlice(Array((line + "\r").utf8)))
        launchedSerial = serial
        DiagnosticLog.shared.info("terminal", "Updated device environment in place · device \(serial.isEmpty ? "none" : serial)")
        return true
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func changeDirectory(to path: String) {
        send("cd -- '" + path.replacingOccurrences(of: "'", with: "'\\''") + "'\r")
    }

    func focus() {
        focusPending = true
        guard let terminal, let window = terminal.window else { return }
        if window.makeFirstResponder(terminal) { focusPending = false }
    }

    func resignFocus() {
        focusPending = false
        guard let terminal, let window = terminal.window, window.firstResponder === terminal else { return }
        window.makeFirstResponder(nil)
    }

    /// Shells without OSC directory reporting still expose their cwd to macOS.
    /// Read the shell, not a foreground child that may use an unrelated directory.
    func refreshCurrentDirectory() {
        guard let terminal, isRunning, terminal.process.shellPid > 0 else { return }
        var info = proc_vnodepathinfo()
        let size = MemoryLayout<proc_vnodepathinfo>.size
        guard proc_pidinfo(terminal.process.shellPid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(size)) == size else { return }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        if !path.isEmpty,
           URL(fileURLWithPath: path).resolvingSymlinksInPath() != URL(fileURLWithPath: currentDirectory).resolvingSymlinksInPath() {
            currentDirectory = path
        }
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard source === terminal else { return }
        self.title = title
        emit(.title(title))
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard source === terminal, let directory else { return }
        currentDirectory = URL(string: directory)?.path ?? directory
        emit(.directory(currentDirectory))
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard source === terminal else { return }
        state = .exited(exitCode)
        emit(.exited(exitCode))
        DiagnosticLog.shared.info("terminal", "shell exited" + (exitCode.map { " · exit \($0)" } ?? ""))
        source.feed(text: "\r\n" + L("[Process exited%@. Click “Restart” to start a new session]",
                                     exitCode.map { " · exit \($0)" } ?? "") + "\r\n")
        onProcessExit?()
    }
}

/// A `ZDOTDIR` that loads the user's own zsh startup files unchanged, then
/// replaces the prompt with a compact one showing project, git branch and device.
enum AdbyZshPrompt {
    // Each wrapper points ZDOTDIR at the user's directory while their file runs
    // (oh-my-zsh keys its compdump off it). After .zshrc it stays there, so zsh
    // itself then reads the user's .zlogin.
    private static let zshenv = #"""
    # Generated by Adby; rewritten on every terminal start.
    ADBY_ZDOTDIR="$ZDOTDIR"
    if [[ -n "${ADBY_USER_ZDOTDIR-}" ]]; then ZDOTDIR="$ADBY_USER_ZDOTDIR"; else ZDOTDIR="$HOME"; fi
    [[ -r "$ZDOTDIR/.zshenv" ]] && source "$ZDOTDIR/.zshenv"
    ADBY_USER_ZDOTDIR="$ZDOTDIR"
    ZDOTDIR="$ADBY_ZDOTDIR"

    """#

    private static let zprofile = #"""
    # Generated by Adby; rewritten on every terminal start.
    ZDOTDIR="$ADBY_USER_ZDOTDIR"
    [[ -r "$ZDOTDIR/.zprofile" ]] && source "$ZDOTDIR/.zprofile"
    ZDOTDIR="$ADBY_ZDOTDIR"

    """#

    private static let zshrc = #"""
    # Generated by Adby; rewritten on every terminal start.
    ZDOTDIR="$ADBY_USER_ZDOTDIR"
    [[ -r "$ZDOTDIR/.zshrc" ]] && source "$ZDOTDIR/.zshrc"
    [[ "$ZDOTDIR" == "$HOME" ]] && unset ZDOTDIR
    unset ADBY_ZDOTDIR ADBY_USER_ZDOTDIR

    _adby_where() {
      local proj="${ADBY_PROJECT_DIR%/}" where
      if [[ -n "$proj" && ( "$PWD" == "$proj" || "$PWD" == "$proj"/* ) ]]; then
        local rel="${PWD#$proj}"
        local -a parts=("${(@s:/:)${rel#/}}")
        if [[ -z "$rel" ]]; then where="${proj:t}"
        elif (( ${#parts} == 1 )); then where="${proj:t}/${parts[1]}"
        else where="${proj:t}/…/${parts[-1]}"
        fi
      else
        where="${(%):-%1~}"
      fi
      print -rn -- "${where//\%/%%}"
    }

    autoload -Uz vcs_info add-zsh-hook
    zstyle ':vcs_info:*' enable git
    zstyle ':vcs_info:git:*' formats ' %b'
    zstyle ':vcs_info:git:*' actionformats ' %b|%a'
    setopt prompt_subst
    _adby_prompt_precmd() {
      vcs_info
      # Themes that rebuild PROMPT in their own precmd run before this hook.
      PROMPT='%F{cyan}$(_adby_where)%f%F{magenta}${vcs_info_msg_0_}%f %F{green}${ADBY_DEVICE_SERIAL:-无设备}%f %(?.%F{blue}.%F{red})❯%f '
      RPROMPT=''
    }
    add-zsh-hook precmd _adby_prompt_precmd

    """#

    /// Writes the wrapper files and returns the directory, or nil on failure.
    static func install() -> String? {
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = support.appendingPathComponent("Adby/zsh", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, body) in [(".zshenv", zshenv), (".zprofile", zprofile), (".zshrc", zshrc)] {
                try body.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            return dir.path
        } catch {
            DiagnosticLog.shared.error("terminal", "Failed to write the built-in prompt, falling back to user config: \(error)")
            return nil
        }
    }
}

final class ThemedContainerView: NSView {
    var onAppearanceChange: (() -> Void)?
    var onNewTerminal: (() -> Void)?
    var onSelectTerminal: ((Int) -> Void)?
    var onWindowChange: (() -> Void)?
    var canPasteFiles: (() -> Bool)?
    var onPasteFiles: ((String) -> Void)?

    private func fileDropText(from pasteboard: NSPasteboard) -> String? {
        guard canPasteFiles?() == true, onPasteFiles != nil,
              let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                               options: [.urlReadingFileURLsOnly: true]) as? [URL]
        else { return nil }
        return TerminalFileDrop.text(for: urls)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSourceOperationMask.contains(.copy),
              fileDropText(from: sender.draggingPasteboard) != nil else { return [] }
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        draggingEntered(sender) == .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSourceOperationMask.contains(.copy),
              let text = fileDropText(from: sender.draggingPasteboard) else { return false }
        onPasteFiles?(text)
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.type == .keyDown, modifiers == .command,
           let window, window.isKeyWindow, window.attachedSheet == nil,
           NSApp.modalWindow == nil,
           let key = event.charactersIgnoringModifiers, let number = Int(key),
           (1...TerminalWorkspace.maximumSessionsRange.upperBound).contains(number), let onSelectTerminal {
            if !event.isARepeat { onSelectTerminal(number - 1) }
            return true
        }
        if event.type == .keyDown, modifiers == .command,
           let window, window.isKeyWindow,
           let responder = window.firstResponder as? LocalProcessTerminalView,
           responder.isDescendant(of: self) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                // SwiftUI's Edit commands do not reliably reach the embedded
                // AppKit responder. Copy before SwiftTerm can clear the selection.
                if responder.selectionActive { responder.copy(self) }
                return true
            case "t":
                if let onNewTerminal {
                    if !event.isARepeat { onNewTerminal() }
                    return true
                }
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    /// The terminal sits inset so text does not touch the panel edges; the
    /// container paints the same surface color behind the padding.
    var terminalFrame: NSRect {
        bounds.insetBy(dx: TerminalPreferences.padding.width, dy: TerminalPreferences.padding.height)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = Theme.resolved(Theme.NS.surface, for: effectiveAppearance).cgColor
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        subviews.forEach { $0.frame = terminalFrame }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        subview.frame = terminalFrame
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onAppearanceChange?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
}

struct EmbeddedTerminalView: NSViewRepresentable {
    let controller: EmbeddedTerminalController

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        controller.container.removeFromSuperview()
        controller.container.frame = host.bounds
        controller.container.autoresizingMask = [.width, .height]
        host.addSubview(controller.container)
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if controller.container.superview !== nsView {
            controller.container.removeFromSuperview()
            controller.container.frame = nsView.bounds
            nsView.addSubview(controller.container)
        }
    }
}

/// Terminal header menu for the preferences above.
/// The settings items are reused both in the standalone size menu and in the
/// compact terminal menu in the workspace view bar.
struct TerminalSettingsMenuItems: View {
    @ObservedObject var controller: EmbeddedTerminalController
    @EnvironmentObject private var terminals: TerminalWorkspace
    @AppStorage(TerminalPreferences.fontChoiceKey) private var storedFontChoice = TerminalFontChoice.jetBrainsMono.rawValue
    @AppStorage(TerminalPreferences.fontSizeKey) private var fontSize = TerminalPreferences.defaultFontSize
    @AppStorage(TerminalPreferences.optionAsMetaKey) private var optionAsMeta = true
    @AppStorage(TerminalPreferences.cursorStyleKey) private var cursorStyle = TerminalPreferences.defaultCursorStyle.tagName
    @AppStorage(TerminalPreferences.builtinPromptKey) private var builtinPrompt = true

    private var effectiveFontSize: Double { TerminalPreferences.normalizedFontSize(fontSize) }
    private var fontChoice: Binding<TerminalFontChoice> {
        Binding(get: { TerminalFontChoice(rawValue: storedFontChoice) ?? .jetBrainsMono },
                set: { storedFontChoice = $0.rawValue })
    }

    private static var cursorChoices: [(CursorStyle, String)] { [
        (.blinkBar, L("Bar (Blinking)")), (.steadyBar, L("Bar")),
        (.blinkBlock, L("Block (Blinking)")), (.steadyBlock, L("Block")),
        (.blinkUnderline, L("Underline (Blinking)")), (.steadyUnderline, L("Underline")),
    ] }

    var body: some View {
        Toggle(L("Use Adby Prompt (Project · Branch · Device)"), isOn: $builtinPrompt)
        Text(builtinPrompt == controller.launchedBuiltinPrompt ? L("When off, your zsh theme is used") : L("Takes effect after “Restart”"))
        Divider()
        Picker(L("Maximum Terminals"), selection: Binding(
            get: { terminals.maximumSessions },
            set: { terminals.maximumSessions = $0 })) {
            ForEach(TerminalWorkspace.maximumSessionsRange, id: \.self) { count in
                Text("\(count)").tag(count)
            }
        }
        Text(L("Each terminal is a full login shell. More than 8 is not offered because memory use grows quickly."))
        Divider()
        Picker(L("Terminal Font"), selection: fontChoice) {
            ForEach(TerminalFontChoice.allCases, id: \.self) { choice in
                Text(choice.displayName).tag(choice)
            }
        }
        Menu(L("Font Size (%@)", Int(effectiveFontSize))) {
            Picker(L("Text Size"), selection: Binding(get: { effectiveFontSize }, set: { fontSize = $0 })) {
                ForEach(9...28, id: \.self) { size in
                    Text("\(size) pt").tag(Double(size))
                }
            }
        }
        Button(L("Increase Font Size")) { fontSize = effectiveFontSize + 1 }
            .disabled(effectiveFontSize >= TerminalPreferences.fontSizeRange.upperBound)
        Button(L("Decrease Font Size")) { fontSize = effectiveFontSize - 1 }
            .disabled(effectiveFontSize <= TerminalPreferences.fontSizeRange.lowerBound)
        Button(L("Default Font Size (%@)", Int(TerminalPreferences.defaultFontSize))) { fontSize = TerminalPreferences.defaultFontSize }
            .disabled(effectiveFontSize == TerminalPreferences.defaultFontSize)
        Divider()
        Picker(L("Cursor"), selection: $cursorStyle) {
            ForEach(Self.cursorChoices, id: \.0.tagName) { Text($0.1).tag($0.0.tagName) }
        }
        Toggle(L("Use Option as Meta Key"), isOn: $optionAsMeta)
    }
}


#endif
