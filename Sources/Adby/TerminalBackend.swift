#if os(macOS)
import AppKit

/// One terminal tab's engine, independent of the terminal kernel.
///
/// Everything the drive layer needs is expressed here in terms of a working
/// directory, an argument vector and an environment, so swapping the terminal
/// kernel only replaces the implementation in `EmbeddedTerminal.swift`. Callers
/// must never downcast `hostView`.
@MainActor
protocol TerminalBackend: AnyObject {
    var state: TerminalState { get }
    var pid: pid_t? { get }
    var title: String { get }
    var currentDirectory: String { get }
    var hasForegroundJob: Bool { get }
    var hostView: NSView { get }
    /// Single-consumer stream of title, directory and exit notifications.
    var events: AsyncStream<TerminalEvent> { get }

    func start(_ launch: TerminalLaunch) throws
    func send(_ text: String)
    func focus()
    func resignFocus()
    func stop()
    func applyPreferences()
}

enum TerminalState: Equatable, Sendable {
    case idle
    case starting
    case running
    /// `nil` when the process died from a signal or the kernel cannot report a code.
    case exited(Int32?)
}

enum TerminalEvent: Sendable {
    case title(String)
    case directory(String)
    case exited(Int32?)
}

/// What a tab should run. `argv` empty means the user's login shell.
struct TerminalLaunch: Sendable {
    var cwd: String
    var argv: [String] = []
    var environment: [String: String] = [:]
    var shellIntegration: Bool = true
    var serial: String = ""

    static func loginShell(directory: String, environment: [String: String], serial: String) -> TerminalLaunch {
        TerminalLaunch(cwd: directory, argv: [], environment: environment,
                       shellIntegration: true, serial: serial)
    }
}

/// Whether a tab survives the process it was started with. Drive-launched
/// command tabs keep their final screen as evidence; an interactive shell keeps
/// today's behaviour (a natural `exit` closes the tab when others remain).
enum TerminalExitPolicy: Sendable {
    case closeTab
    case keepTab
}

enum TerminalBackendError: Error, LocalizedError {
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .launchFailed(let reason): return reason
        }
    }
}
#endif
