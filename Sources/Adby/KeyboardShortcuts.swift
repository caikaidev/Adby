#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Posted by the New Worktree shortcut; AdbyView owns the sheet state.
extension Notification.Name {
    static let adbyOpenNewWorktree = Notification.Name("adby.openNewWorktree")
}

struct AppShortcut: Codable, Equatable {
    let key: String
    let modifiers: UInt

    static let modifierMask: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    var display: String {
        (flags.contains(.control) ? "⌃" : "") +
        (flags.contains(.option) ? "⌥" : "") +
        (flags.contains(.shift) ? "⇧" : "") +
        (flags.contains(.command) ? "⌘" : "") + key.uppercased()
    }

    init(key: String, flags: NSEvent.ModifierFlags) {
        self.key = key.lowercased()
        modifiers = flags.intersection(Self.modifierMask).rawValue
    }

    init(event: NSEvent) {
        // charactersIgnoringModifiers still applies Shift (e.g. Shift-1 becomes "!").
        // Store the base key so shifted digits and Option combinations can be recorded.
        self.init(key: event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? "",
                  flags: event.modifierFlags)
    }

    // Require Command so ordinary typing and terminal control sequences stay intact.
    var isValid: Bool {
        key.count == 1 && key.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
            && flags.contains(.command) && flags == flags.intersection(Self.modifierMask)
    }

    var isReserved: Bool {
        if flags == .command { return ["1", "2", "3", "4", "5", "6", "7", "8", "a", "c", "d", "f", "h", "m", "n", "p", "q", "r", "s", "t", "v", "w", "x", "z"].contains(key) }
        if flags == [.command, .shift] { return ["z", "w", "q"].contains(key) }
        if flags == [.command, .option] { return ["h", "m", "w"].contains(key) }
        return false
    }
}

struct ShortcutCommand: Identifiable {
    let id: String
    let title: String
    var enabled = true
    let perform: () -> Void
}

@MainActor
final class KeyboardShortcuts: ObservableObject {
    static let storageKey = "adby.keyboardShortcuts.v2"
    static let legacyStorageKey = "adby.keyboardShortcuts.v1"
    static let defaults = ["screenshot": AppShortcut(key: "s", flags: [.command, .shift]),
                           "sourceSearch": AppShortcut(key: "o", flags: .command),
                           "newWorktree": AppShortcut(key: "n", flags: [.command, .shift])]
    @Published private(set) var bindings: [String: AppShortcut]
    @Published private(set) var recordingID: String?
    @Published private(set) var error: String?
    private let preferences: UserDefaults
    private weak var recordingWindow: NSWindow?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        let migrating = preferences.data(forKey: Self.storageKey) == nil
        if let data = preferences.data(forKey: Self.storageKey) ?? preferences.data(forKey: Self.legacyStorageKey),
           let saved = try? JSONDecoder().decode([String: AppShortcut].self, from: data) {
            var clean: [String: AppShortcut] = [:]
            for id in saved.keys.sorted() {
                if let binding = saved[id], binding.isValid, !binding.isReserved,
                   !clean.values.contains(binding) { clean[id] = binding }
            }
            bindings = clean
            if migrating, !clean.values.contains(Self.defaults["sourceSearch"]!) {
                bindings["sourceSearch"] = Self.defaults["sourceSearch"]
            }
        } else {
            bindings = Self.defaults
        }
        // Upgrades: the New Worktree shortcut joins previously saved bindings,
        // unless its default key is already taken by another command. Skipped
        // when nothing survived cleanup so garbage input stays empty.
        if !bindings.isEmpty, bindings["newWorktree"] == nil, let defaultWorktree = Self.defaults["newWorktree"],
           !bindings.values.contains(defaultWorktree) {
            bindings["newWorktree"] = defaultWorktree
        }
        save()
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    func install(commands: @escaping () -> [ShortcutCommand]) {
        guard monitor == nil else { return }
        // Intentionally local only: never register global hotkeys or a global event monitor.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.handle(event, isActive: NSApp.isActive, keyWindow: NSApp.keyWindow,
                                   modalWindow: NSApp.modalWindow, commands: commands())
            }
            return consumed ? nil : event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelRecording() }
        }
    }

    /// Returns true only when this event belongs to the active app and was consumed.
    func handle(_ event: NSEvent, isActive: Bool, keyWindow: NSWindow?,
                modalWindow: NSWindow?, commands: [ShortcutCommand]) -> Bool {
        guard isActive, event.type == .keyDown, let keyWindow,
              event.window === keyWindow, modalWindow == nil,
              keyWindow.attachedSheet == nil, keyWindow.sheetParent == nil else { return false }
        if let id = recordingID {
            guard recordingWindow === keyWindow else { cancelRecording(); return false }
            guard !event.isARepeat else { return true }
            if event.keyCode == 53 { cancelRecording(); return true }
            let binding = AppShortcut(event: event)
            if set(binding, for: id) { cancelRecording() }
            return true
        }
        let binding = AppShortcut(event: event)
        guard let command = commands.first(where: { bindings[$0.id] == binding }) else { return false }
        // Swallow repeats/disabled commands instead of leaking them to the terminal.
        if !event.isARepeat, command.enabled { command.perform() }
        return true
    }

    @discardableResult
    func set(_ binding: AppShortcut, for id: String) -> Bool {
        guard binding.isValid else {
            error = L("Use Command plus a letter or number, optionally with Shift, Option or Control.")
            return false
        }
        guard !binding.isReserved else {
            error = L("This shortcut is reserved for editing or window commands.")
            return false
        }
        guard !bindings.contains(where: { $0.key != id && $0.value == binding }) else {
            error = L("This shortcut is already assigned. Clear its other binding first.")
            return false
        }
        bindings[id] = binding
        error = nil
        save()
        return true
    }

    func record(_ id: String, window: NSWindow?) {
        guard let window else { return }
        error = nil
        recordingWindow = window
        recordingID = id
    }

    func cancelRecording() {
        recordingID = nil
        recordingWindow = nil
        error = nil
    }

    func clear(_ id: String) {
        cancelRecording()
        bindings.removeValue(forKey: id)
        save()
    }

    func restoreDefaults() {
        cancelRecording()
        bindings = Self.defaults
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(bindings) { preferences.set(data, forKey: Self.storageKey) }
    }

    func title(_ command: ShortcutCommand) -> String {
        guard let binding = bindings[command.id] else { return command.title }
        return "\(command.title)    \(binding.display)"
    }
}

extension AdbyModel {
    /// `openNewWorktree` opens the New Worktree sheet; `canAddWorktree` keeps
    /// the shortcut disabled when no repository is open or the tab limit is
    /// reached, matching the toolbar's New Worktree button.
    func shortcutCommands(openInspector: @escaping () -> Void,
                          openNewWorktree: @escaping () -> Void = {},
                          canAddWorktree: @escaping () -> Bool = { true }) -> [ShortcutCommand] {
        config.actions.map { action in
            ShortcutCommand(id: "action:\(action.id)", title: action.title,
                            enabled: runningActionID == nil && !projectPath.isEmpty &&
                                (!action.requiresDevice || selectedDeviceReady)) {
                self.runAction(action, in: self.activeCheckoutProvider?())
            }
        } + [
            ShortcutCommand(id: "screenshot", title: L("Screenshot"), enabled: canCaptureScreenshot) {
                self.captureScreenshot()
            },
            ShortcutCommand(id: "inspector", title: L("Inspect"), perform: openInspector),
            ShortcutCommand(id: "newWorktree", title: L("New Worktree"),
                            enabled: !projectPath.isEmpty && canAddWorktree()) {
                openNewWorktree()
            },
            ShortcutCommand(id: "sourceSearch", title: L("Source Search")) {
                SourceBrowser.shared.show()
            },
            ShortcutCommand(id: "mirror", title: mirrorVisible ? L("Hide Mirror") : L("Mirror")) {
                self.toggleMirrorPane()
            },
            ShortcutCommand(id: "refreshDevices", title: L("Refresh ADB devices")) { self.refreshDevices() },
            ShortcutCommand(id: "stopScript", title: L("Stop Script"), enabled: runningActionID != nil) {
                self.cancelAction()
            }
        ]
    }
}

struct KeyboardShortcutsView: View {
    static let windowID = "keyboard-shortcuts"
    @ObservedObject var shortcuts: KeyboardShortcuts
    @ObservedObject var model: AdbyModel
    @EnvironmentObject private var language: LanguageSettings

    /// Tall enough to show every row; a list taller than the screen scrolls
    /// with a visible scroller instead of running past the bottom edge.
    private func windowHeight(rows: Int) -> CGFloat {
        let content = 250 + CGFloat(rows) * 34
        let screen = (NSScreen.main?.visibleFrame.height ?? 800) - 80
        return max(440, min(content, screen))
    }

    var body: some View {
        let commands = model.shortcutCommands(openInspector: {})
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Keyboard Shortcuts")).font(.title2)
            Text(L("Shortcuts only work while Adby has focus. Click Record, then press a key combination. Escape cancels."))
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(commands) { command in
                        HStack {
                            Text(command.title)
                            Spacer()
                            Button(shortcuts.recordingID == command.id ? L("Press shortcut…") :
                                    shortcuts.bindings[command.id]?.display ?? L("Record")) {
                                shortcuts.record(command.id, window: NSApp.keyWindow)
                            }
                            .frame(minWidth: 130)
                            Button(L("Clear")) { shortcuts.clear(command.id) }
                                .disabled(shortcuts.bindings[command.id] == nil && shortcuts.recordingID != command.id)
                        }
                    }
                }
                .padding(.trailing, 14)
            }
            .scrollIndicators(.visible)
            if let error = shortcuts.error { Text(error).foregroundStyle(Theme.danger) }
            Text(L("Use Command plus a letter or number, optionally with Shift, Option or Control."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("Restore Defaults")) { shortcuts.restoreDefaults() }
                Spacer()
                if shortcuts.recordingID != nil {
                    Button(L("Cancel")) { shortcuts.cancelRecording() }
                }
            }
        }
        .padding(24)
        .frame(width: 580, height: windowHeight(rows: commands.count))
        .id(language.language)
        .onDisappear { shortcuts.cancelRecording() }
    }
}
#endif
