import Foundation

/// Protocol v1 shared by the `adby` CLI and the in-app drive server.
///
/// Keep this file free of UI and terminal-kernel types: it is compiled into
/// `AdbyCore`, used by tests, and must survive a terminal-backend swap.
public enum DriveProtocolVersion {
    public static let current = 1
}

public enum DrivePage: String, Codable, CaseIterable, Sendable {
    case terminal, changes, split, logcat, mirror, inspect
}

public enum DriveWindow: String, Codable, CaseIterable, Sendable {
    case agent, shortcuts
}

public enum DriveTabPolicy: String, Codable, CaseIterable, Sendable {
    case reuse, new
}

public enum DriveWait: String, Codable, CaseIterable, Sendable {
    case ready, started, exit, capture
}

public struct DriveProjectRef: Codable, Sendable, Equatable {
    public var path: String
    public var alias: String?

    public init(path: String, alias: String? = nil) {
        self.path = path
        self.alias = alias
    }
}

public struct DriveRoute: Codable, Sendable, Equatable {
    public var page: DrivePage
    public var window: DriveWindow?

    public init(page: DrivePage = .terminal, window: DriveWindow? = nil) {
        self.page = page
        self.window = window
    }
}

public struct DriveTerminalSpec: Codable, Sendable, Equatable {
    /// Working directory for the new tab; defaults to the project path.
    public var cwd: String?
    /// Exact argument vector. `argv[0]` is the executable. Empty means login shell.
    public var argv: [String]?
    /// Convenience form run through the login shell (`$SHELL -lc`).
    public var command: String?
    public var env: [String: String]?
    public var tab: DriveTabPolicy?

    public init(cwd: String? = nil, argv: [String]? = nil, command: String? = nil,
                env: [String: String]? = nil, tab: DriveTabPolicy? = nil) {
        self.cwd = cwd
        self.argv = argv
        self.command = command
        self.env = env
        self.tab = tab
    }

    public var needsTerminal: Bool {
        cwd != nil || argv != nil || command != nil || tab == .new
    }
}

public struct DriveOpenParams: Codable, Sendable, Equatable {
    public var project: DriveProjectRef
    public var route: DriveRoute?
    public var terminal: DriveTerminalSpec?
    public var wait: DriveWait?
    public var focus: Bool?
    public var timeoutMs: Int?

    public init(project: DriveProjectRef, route: DriveRoute? = nil,
                terminal: DriveTerminalSpec? = nil, wait: DriveWait? = nil,
                focus: Bool? = nil, timeoutMs: Int? = nil) {
        self.project = project
        self.route = route
        self.terminal = terminal
        self.wait = wait
        self.focus = focus
        self.timeoutMs = timeoutMs
    }
}

public struct DriveRequest: Codable, Sendable, Equatable {
    public enum Method: String, Codable, Sendable {
        case open, list
    }

    public var v: Int
    public var id: String
    public var method: Method
    public var params: DriveOpenParams?

    public init(id: String = UUID().uuidString, method: Method = .open, params: DriveOpenParams? = nil,
                v: Int = DriveProtocolVersion.current) {
        self.v = v
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct DriveTabState: Codable, Sendable, Equatable {
    public var created: Bool
    public var pid: Int32?
    public var state: String
    public var exitCode: Int32?

    public init(created: Bool, pid: Int32?, state: String, exitCode: Int32? = nil) {
        self.created = created
        self.pid = pid
        self.state = state
        self.exitCode = exitCode
    }
}

public struct DriveCaptureState: Codable, Sendable, Equatable {
    public var ok: Bool
    public var backend: String?
    public var nodeCount: Int?
    public var message: String?

    public init(ok: Bool, backend: String? = nil, nodeCount: Int? = nil, message: String? = nil) {
        self.ok = ok
        self.backend = backend
        self.nodeCount = nodeCount
        self.message = message
    }
}

public struct DriveOpenResult: Codable, Sendable, Equatable {
    public var project: String
    public var repository: String
    public var page: DrivePage
    /// What the window actually shows; a narrow window can downgrade `split`.
    public var pageApplied: DrivePage
    /// False for a non-Git project, where terminals are unavailable.
    public var terminals: Bool
    public var warning: String?
    public var tab: DriveTabState?
    public var commandExitCode: Int32?
    public var signal: String?
    public var capture: DriveCaptureState?
    public var openTabs: Int?

    public init(project: String, repository: String, page: DrivePage, pageApplied: DrivePage,
                terminals: Bool, warning: String? = nil, tab: DriveTabState? = nil,
                commandExitCode: Int32? = nil, signal: String? = nil,
                capture: DriveCaptureState? = nil, openTabs: Int? = nil) {
        self.project = project
        self.repository = repository
        self.page = page
        self.pageApplied = pageApplied
        self.terminals = terminals
        self.warning = warning
        self.tab = tab
        self.commandExitCode = commandExitCode
        self.signal = signal
        self.capture = capture
        self.openTabs = openTabs
    }
}

public struct DriveError: Codable, Sendable, Equatable, Error {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}

public struct DriveResponse: Codable, Sendable, Equatable {
    public var v: Int
    public var id: String
    public var ok: Bool
    public var result: DriveOpenResult?
    public var error: DriveError?

    public init(id: String, result: DriveOpenResult, v: Int = DriveProtocolVersion.current) {
        self.v = v
        self.id = id
        self.ok = true
        self.result = result
        self.error = nil
    }

    public init(id: String, error: DriveError, v: Int = DriveProtocolVersion.current) {
        self.v = v
        self.id = id
        self.ok = false
        self.result = nil
        self.error = error
    }

    public static func failure(id: String, code: String, message: String) -> DriveResponse {
        DriveResponse(id: id, error: DriveError(code: code, message: message))
    }
}

public enum DriveErrorCode {
    public static let badRequest = "badRequest"
    public static let busy = "busy"
    public static let noProject = "noProject"
    public static let needsGit = "needsGit"
    public static let limitReached = "limitReached"
    public static let inspectorFailed = "inspectorFailed"
    public static let timeout = "timeout"
    public static let unsupported = "unsupported"
    public static let unreachable = "unreachable"
    public static let commandFailed = "commandFailed"
    public static let internalError = "internal"
}

/// Stable process exit codes. Never carries the commanded process's status.
public enum DriveExitCode: Int32 {
    case ok = 0
    case usage = 2
    case badRequest = 3
    case noProject = 4
    case timeout = 5
    case unreachable = 6
    case unsupported = 7
    case limitReached = 8

    public static func forErrorCode(_ code: String) -> DriveExitCode {
        switch code {
        case DriveErrorCode.badRequest: return .badRequest
        case DriveErrorCode.noProject, DriveErrorCode.needsGit: return .noProject
        case DriveErrorCode.timeout: return .timeout
        case DriveErrorCode.unsupported: return .unsupported
        case DriveErrorCode.limitReached: return .limitReached
        case DriveErrorCode.unreachable: return .unreachable
        default: return .badRequest
        }
    }

    public var message: String {
        switch self {
        case .ok: return "ok"
        case .usage: return "usage"
        case .badRequest: return "bad request"
        case .noProject: return "no project"
        case .timeout: return "timed out"
        case .unreachable: return "app unreachable"
        case .unsupported: return "unsupported"
        case .limitReached: return "terminal limit reached"
        }
    }
}

public enum DrivePaths {
    public static func supportDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Adby", isDirectory: true)
    }

    public static func socketURL() -> URL {
        supportDirectory().appendingPathComponent("drive.v1.sock")
    }

    public static func aliasesURL() -> URL {
        supportDirectory().appendingPathComponent("cli.json")
    }

    public static func instanceLockURL() -> URL {
        supportDirectory().appendingPathComponent("instance.lock")
    }
}

// MARK: - Aliases

public struct DriveAliasEntry: Codable, Sendable, Equatable {
    public var path: String
    public var addedAt: Date

    public init(path: String, addedAt: Date = Date()) {
        self.path = path
        self.addedAt = addedAt
    }
}

public struct DriveAliasStore {
    public private(set) var entries: [String: DriveAliasEntry]
    private let url: URL

    public init(url: URL = DrivePaths.aliasesURL(), entries: [String: DriveAliasEntry] = [:]) {
        self.url = url
        self.entries = entries
    }

    public static func load(url: URL = DrivePaths.aliasesURL()) -> DriveAliasStore {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder.drive.decode([String: DriveAliasEntry].self, from: data)
        else { return DriveAliasStore(url: url) }
        return DriveAliasStore(url: url, entries: decoded)
    }

    /// Overwrites without prompting: this is a CLI, and the log records both paths.
    @discardableResult
    public mutating func bind(alias: String, path: String) throws -> DriveAliasEntry? {
        let previous = entries[alias]
        entries[alias] = DriveAliasEntry(path: path)
        try save()
        return previous
    }

    @discardableResult
    public mutating func remove(alias: String) throws -> Bool {
        guard entries.removeValue(forKey: alias) != nil else { return false }
        try save()
        return true
    }

    public func resolve(_ alias: String) -> String? { entries[alias]?.path }

    public func exists(_ alias: String) -> Bool {
        guard let path = entries[alias]?.path else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONEncoder.drive.encode(entries)
        try data.write(to: url, options: .atomic)
    }
}

// MARK: - Wire

public enum DriveWire {
    public static let newline = UInt8(ascii: "\n")
    /// Requests and responses are a single line each; anything larger is a bug.
    public static let maximumLineBytes = 1 << 20

    public static func encode(_ response: DriveResponse) throws -> Data {
        var data = try JSONEncoder.drive.encode(response)
        data.append(newline)
        return data
    }

    public static func encode(_ request: DriveRequest) throws -> Data {
        var data = try JSONEncoder.drive.encode(request)
        data.append(newline)
        return data
    }

    public static func decodeRequest(_ data: Data) throws -> DriveRequest {
        try JSONDecoder.drive.decode(DriveRequest.self, from: data)
    }
}

public extension JSONEncoder {
    static var drive: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

public extension JSONDecoder {
    static var drive: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// 60-second idempotency window: retrying the same request id must not create a
/// second tab.
public final class DriveResultCache {
    private var entries: [String: (stored: Date, response: DriveResponse)] = [:]
    private let ttl: TimeInterval
    private let capacity: Int

    public init(ttl: TimeInterval = 60, capacity: Int = 32) {
        self.ttl = ttl
        self.capacity = capacity
    }

    public func cached(_ id: String, now: Date = Date()) -> DriveResponse? {
        guard let entry = entries[id] else { return nil }
        guard now.timeIntervalSince(entry.stored) <= ttl else {
            entries[id] = nil
            return nil
        }
        return entry.response
    }

    public func store(_ response: DriveResponse, now: Date = Date()) {
        prune(now: now)
        if entries.count >= capacity, let oldest = entries.min(by: { $0.value.stored < $1.value.stored })?.key {
            entries[oldest] = nil
        }
        entries[response.id] = (now, response)
    }

    private func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.stored) <= ttl }
    }
}
