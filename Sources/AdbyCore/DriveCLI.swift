import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// `adby` command-line surface. Parsing lives in `AdbyCore` so it is testable
/// without launching the app.
public enum DriveCommand: Equatable, Sendable {
    case open(DriveCLIOpen)
    case bind(alias: String, path: String)
    case unbind(alias: String)
    case list(json: Bool)
    case help
    case version
}

public struct DriveCLIOpen: Equatable, Sendable {
    public var target: String
    public var page: DrivePage
    public var window: DriveWindow?
    public var tab: DriveTabPolicy?
    public var cwd: String?
    public var command: String?
    public var wait: DriveWait
    public var timeout: TimeInterval
    /// Distinguishes the default bound from an explicit `--timeout`: `--wait exit`
    /// waits for the command without a bound unless the caller asked for one.
    public var timeoutWasExplicit: Bool
    /// Request id for scripted retries: the same id returns the first result
    /// instead of creating a second tab.
    public var requestID: String?
    public var json: Bool
    public var focus: Bool

    public init(target: String, page: DrivePage = .terminal, window: DriveWindow? = nil,
                tab: DriveTabPolicy? = nil, cwd: String? = nil, command: String? = nil,
                wait: DriveWait = .ready, timeout: TimeInterval = 15,
                timeoutWasExplicit: Bool = false, requestID: String? = nil,
                json: Bool = false, focus: Bool = true) {
        self.target = target
        self.page = page
        self.window = window
        self.tab = tab
        self.cwd = cwd
        self.command = command
        self.wait = wait
        self.timeout = timeout
        self.timeoutWasExplicit = timeoutWasExplicit
        self.requestID = requestID
        self.json = json
        self.focus = focus
    }
}

public enum DriveCLIError: Error, Equatable, LocalizedError {
    case usage(String)
    case badRequest(String)

    public var errorDescription: String? {
        switch self {
        case .usage(let message), .badRequest(let message): return message
        }
    }
}

public enum DriveCLIParser {
    public static let usage = """
    Usage:
      adby open <path|alias> [--page terminal|changes|split|logcat|mirror|inspect]
                [--window agent|shortcuts] [--tab reuse|new] [--cwd <dir>]
                [--command <line>] [--wait ready|started|exit|capture]
                [--timeout <seconds>] [--id <request-id>] [--no-focus] [--json]
      adby bind <alias> <path>
      adby unbind <alias>
      adby list [--json]
    """

    public static func parse(_ arguments: [String]) throws -> DriveCommand {
        guard let first = arguments.first else { throw DriveCLIError.usage(usage) }
        let rest = Array(arguments.dropFirst())
        switch first {
        case "open": return .open(try parseOpen(rest))
        case "bind": return try parseBind(rest)
        case "unbind": return try parseUnbind(rest)
        case "list": return try parseList(rest)
        case "help", "-h", "--help": return .help
        case "version", "--version": return .version
        default:
            throw DriveCLIError.usage("Unknown command: \(first)\n\n\(usage)")
        }
    }

    private static func parseOpen(_ arguments: [String]) throws -> DriveCLIOpen {
        var open = DriveCLIOpen(target: "")
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--page":
                let value = try next(arguments, &index, for: argument)
                guard let page = DrivePage(rawValue: value) else {
                    throw DriveCLIError.badRequest("Unknown page: \(value). Use \(DrivePage.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                open.page = page
            case "--window":
                let value = try next(arguments, &index, for: argument)
                guard let window = DriveWindow(rawValue: value) else {
                    throw DriveCLIError.badRequest("Unknown window: \(value).")
                }
                open.window = window
            case "--tab":
                let value = try next(arguments, &index, for: argument)
                guard let tab = DriveTabPolicy(rawValue: value) else {
                    throw DriveCLIError.badRequest("Unknown tab policy: \(value). Use reuse or new.")
                }
                open.tab = tab
            case "--cwd":
                open.cwd = try next(arguments, &index, for: argument)
            case "--command":
                open.command = try next(arguments, &index, for: argument)
            case "--wait":
                let value = try next(arguments, &index, for: argument)
                guard let wait = DriveWait(rawValue: value) else {
                    throw DriveCLIError.badRequest("Unknown wait mode: \(value).")
                }
                open.wait = wait
            case "--timeout":
                let value = try next(arguments, &index, for: argument)
                guard let seconds = TimeInterval(value), seconds > 0, seconds <= 3600 else {
                    throw DriveCLIError.badRequest("Invalid --timeout: \(value)")
                }
                open.timeout = seconds
                open.timeoutWasExplicit = true
            case "--id":
                let value = try next(arguments, &index, for: argument)
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw DriveCLIError.badRequest("--id must not be empty")
                }
                open.requestID = value
            case "--json":
                open.json = true
            case "--no-focus":
                open.focus = false
            case "--focus":
                open.focus = true
            default:
                guard !argument.hasPrefix("-") else {
                    throw DriveCLIError.badRequest("Unknown option: \(argument)")
                }
                guard open.target.isEmpty else {
                    throw DriveCLIError.badRequest("Unexpected argument: \(argument)")
                }
                open.target = argument
            }
            index += 1
        }
        guard !open.target.isEmpty else { throw DriveCLIError.usage("Missing project path or alias.\n\n\(usage)") }
        if open.wait == .capture, open.page != .inspect {
            throw DriveCLIError.badRequest("--wait capture requires --page inspect")
        }
        if open.wait == .exit, open.command == nil {
            throw DriveCLIError.badRequest("--wait exit requires --command")
        }
        return open
    }

    private static func parseBind(_ arguments: [String]) throws -> DriveCommand {
        guard arguments.count == 2, !arguments[0].hasPrefix("-"), !arguments[1].hasPrefix("-") else {
            throw DriveCLIError.usage("adby bind <alias> <path>")
        }
        guard !arguments[0].contains("/") else {
            throw DriveCLIError.badRequest("Alias must not contain '/': \(arguments[0])")
        }
        return .bind(alias: arguments[0], path: arguments[1])
    }

    private static func parseUnbind(_ arguments: [String]) throws -> DriveCommand {
        guard arguments.count == 1, !arguments[0].hasPrefix("-") else {
            throw DriveCLIError.usage("adby unbind <alias>")
        }
        return .unbind(alias: arguments[0])
    }

    private static func parseList(_ arguments: [String]) throws -> DriveCommand {
        var json = false
        for argument in arguments {
            switch argument {
            case "--json": json = true
            default: throw DriveCLIError.badRequest("Unknown option: \(argument)")
            }
        }
        return .list(json: json)
    }

    private static func next(_ arguments: [String], _ index: inout Int, for flag: String) throws -> String {
        guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else {
            throw DriveCLIError.badRequest("Missing value for \(flag)")
        }
        index += 1
        return arguments[index]
    }
}

// MARK: - Paths

public enum DrivePathResolver {
    /// Expands `~`, makes the path absolute and resolves symlinks. Returns nil
    /// when the path does not exist.
    public static func canonical(_ raw: String, relativeTo base: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                                 fileManager: FileManager = .default) -> String? {
        guard !raw.isEmpty else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded)
        let standardized = url.standardizedFileURL
        guard fileManager.fileExists(atPath: standardized.path) else { return nil }
        return standardized.resolvingSymlinksInPath().path
    }

    public static func resolveTarget(_ target: String, store: DriveAliasStore,
                                     relativeTo base: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                                     fileManager: FileManager = .default) -> String? {
        if !target.contains("/"), let aliased = store.resolve(target) {
            return canonical(aliased, relativeTo: base, fileManager: fileManager)
        }
        return canonical(target, relativeTo: base, fileManager: fileManager)
    }
}

// MARK: - Client

public enum DriveClientError: Error, LocalizedError, Equatable {
    case unavailable(String)
    case timeout
    case protocolViolation(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .timeout: return "Timed out waiting for Adby"
        case .protocolViolation(let message): return message
        }
    }
}

public enum DriveClient {
    /// One request per connection, NDJSON, socket closed after the response.
    public static func send(_ request: DriveRequest, socketURL: URL, timeout: TimeInterval) throws -> DriveResponse {
        let payload = try DriveWire.encode(request)
        let responseData = try roundTrip(payload, socketURL: socketURL, timeout: timeout)
        guard let line = responseData.split(separator: DriveWire.newline, maxSplits: 1,
                                            omittingEmptySubsequences: false).first, !line.isEmpty else {
            throw DriveClientError.protocolViolation("Empty response")
        }
        do {
            return try JSONDecoder.drive.decode(DriveResponse.self, from: Data(line))
        } catch {
            throw DriveClientError.protocolViolation("Malformed response: \(error.localizedDescription)")
        }
    }

    public static func waitForSocket(_ socketURL: URL, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if isListening(socketURL) { return true }
            usleep(50_000)
        } while Date() < deadline
        return false
    }

    /// Probes whether a server is accepting on the socket. A stale socket file
    /// after a crash is not listening, which is why this connects instead of
    /// checking the path.
    public static func isListening(_ socketURL: URL) -> Bool {
        let path = socketURL.path
        guard path.utf8.count < 104 else { return false }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    static func roundTrip(_ payload: Data, socketURL: URL, timeout: TimeInterval) throws -> Data {
        let path = socketURL.path
        guard path.utf8.count < 104 else {
            throw DriveClientError.unavailable("Socket path is too long (\(path.utf8.count) bytes)")
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw DriveClientError.unavailable("Cannot create a socket: \(errnoDescription())")
        }
        defer { close(descriptor) }

        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: Array(path.utf8))
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connected != 0 {
            let code = errno
            if code == ENOENT || code == ECONNREFUSED {
                throw DriveClientError.unavailable("Adby is not listening at \(path)")
            }
            throw DriveClientError.unavailable("Cannot connect: \(String(cString: strerror(code)))")
        }

        try payload.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if written <= 0 {
                    if errno == EINTR { continue }
                    throw DriveClientError.unavailable("Cannot write the request: \(errnoDescription())")
                }
                offset += written
            }
        }
        _ = shutdown(descriptor, SHUT_WR)

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                response.append(contentsOf: buffer[0..<count])
                if response.count > DriveWire.maximumLineBytes {
                    throw DriveClientError.protocolViolation("Response is too large")
                }
                if response.last == DriveWire.newline { break }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                throw DriveClientError.timeout
            } else {
                throw DriveClientError.unavailable("Cannot read the response: \(errnoDescription())")
            }
        }
        guard !response.isEmpty else { throw DriveClientError.protocolViolation("Connection closed without a response") }
        return response
    }

    private static func errnoDescription() -> String { String(cString: strerror(errno)) }
}
