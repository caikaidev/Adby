import Foundation

// Layering: AdbyAgentKit only knows ACP. It owns the child process, JSON-RPC
// correlation and the host callbacks (permissions, file writes, session events).
// Adby supplies the UI policy; Android capabilities belong in an MCP server that
// is injected through `newSession(cwd:mcpServers:)`.

public struct ACPClientInfo: Sendable, Equatable {
    public var name: String
    public var title: String?
    public var version: String

    public init(name: String, title: String? = nil, version: String) {
        self.name = name
        self.title = title
        self.version = version
    }

    public static let adby = ACPClientInfo(name: "Adby", title: "Adby", version: ACPAgentClient.version)
}

public struct ACPLaunchConfiguration: Sendable, Equatable {
    public var executableURL: URL
    public var arguments: [String]
    public var workingDirectory: URL?
    public var environment: [String: String]

    public init(
        executableURL: URL,
        arguments: [String] = ["acp"],
        workingDirectory: URL? = nil,
        environment: [String: String] = [:]
    ) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
    }
}

/// Host callbacks. Defaults are safe: permissions are rejected and file writes
/// outside the workspace are refused.
public struct ACPHostRouter: ACPClientEndpoint {
    public typealias PermissionHandler = @Sendable (ACPPermissionRequest) async -> ACPPermissionDecision
    public typealias FileReadHandler = @Sendable (ACPReadFileRequest) async throws -> ACPReadFileResult
    public typealias FileWriteHandler = @Sendable (ACPWriteFileRequest) async throws -> Void

    public typealias UpdateHandler = @Sendable (ACPSessionUpdate) async -> Void
    fileprivate let updateHandler: UpdateHandler?
    private let permissionHandler: PermissionHandler
    private let fileReadHandler: FileReadHandler
    private let fileWriteHandler: FileWriteHandler

    public init(
        permissionHandler: @escaping PermissionHandler = { $0.rejection },
        updateHandler: UpdateHandler? = nil,
        fileReadHandler: @escaping FileReadHandler = { _ in
            throw ACPRPCError.internalError("fs/read_text_file is not wired to a workspace reader")
        },
        fileWriteHandler: @escaping FileWriteHandler = { _ in
            throw ACPRPCError.internalError("fs/write_text_file is not wired to a workspace writer")
        }
    ) {
        self.updateHandler = updateHandler
        self.permissionHandler = permissionHandler
        self.fileReadHandler = fileReadHandler
        self.fileWriteHandler = fileWriteHandler
    }

    public func handleRequest(method: String, params: JSONValue) async throws -> JSONValue {
        switch method {
        case "session/request_permission":
            let request: ACPPermissionRequest
            do {
                request = try ACPPermissionRequest(json: params)
            } catch {
                throw ACPRPCError.invalidParams((error as? ACPConnectionError)?.message ?? "\(error)")
            }
            return (await permissionHandler(request)).json
        case "fs/read_text_file":
            let request: ACPReadFileRequest
            do {
                request = try ACPReadFileRequest(json: params)
            } catch {
                throw ACPRPCError.invalidParams((error as? ACPConnectionError)?.message ?? "\(error)")
            }
            return (try await fileReadHandler(request)).json
        case "fs/write_text_file":
            let request: ACPWriteFileRequest
            do {
                request = try ACPWriteFileRequest(json: params)
            } catch {
                throw ACPRPCError.invalidParams((error as? ACPConnectionError)?.message ?? "\(error)")
            }
            try await fileWriteHandler(request)
            return .object([:])
        default:
            throw ACPRPCError.methodNotFound(method)
        }
    }
}

/// Reads agent-requested files only below the session root, with the protocol's
/// 1-based `line` and `limit` windowing.
public struct ACPWorkspaceFileReader: Sendable {
    public static let byteLimit = 4 * 1024 * 1024
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    public func read(_ request: ACPReadFileRequest) throws -> ACPReadFileResult {
        let target = URL(fileURLWithPath: request.path).standardizedFileURL
        let resolved = target.resolvingSymlinksInPath()
        guard resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") else {
            throw ACPConnectionError.pathOutsideWorkspace(request.path)
        }
        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.byteLimit) ?? Data()
        guard data.count < Self.byteLimit else {
            throw ACPRPCError.invalidParams("File is larger than \(Self.byteLimit) bytes")
        }
        var text = String(decoding: data, as: UTF8.self)
        if request.line != nil || request.limit != nil {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let start = max(0, (request.line ?? 1) - 1)
            let end = request.limit.map { min(lines.count, start + max(0, $0)) } ?? lines.count
            text = lines.indices.contains(start) ? lines[start..<max(start, end)].joined(separator: "\n") : ""
        }
        return ACPReadFileResult(content: text)
    }
}

/// Writes agent edits only below the session root.
public struct ACPWorkspaceFileWriter: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    public func write(_ request: ACPWriteFileRequest) throws {
        let target = URL(fileURLWithPath: request.path).standardizedFileURL
        let parent = target.deletingLastPathComponent().resolvingSymlinksInPath()
        let resolvedPath = parent.appendingPathComponent(target.lastPathComponent).path
        guard resolvedPath.hasPrefix(root.path + "/") else {
            throw ACPConnectionError.pathOutsideWorkspace(request.path)
        }
        try Data(request.content.utf8).write(to: URL(fileURLWithPath: resolvedPath), options: .atomic)
    }
}

private struct ACPEventForwardingEndpoint<Base: ACPClientEndpoint>: ACPClientEndpoint {
    let base: Base
    let consume: ACPHostRouter.UpdateHandler?
    let continuation: AsyncStream<ACPSessionUpdate>.Continuation

    func handleRequest(method: String, params: JSONValue) async throws -> JSONValue {
        try await base.handleRequest(method: method, params: params)
    }

    func handleNotification(method: String, params: JSONValue) async {
        if method == "session/update", let update = ACPSessionUpdate(params: params) {
            // Await the UI consumer in wire order, including the last chunk
            // before a prompt reply. Stream-only clients may drain later.
            if let consume { await consume(update) }
            else { continuation.yield(update) }
        }
        await base.handleNotification(method: method, params: params)
    }
}

/// ACP Host facade for Adby: one child process, one connection, one event stream.
public final class ACPAgentClient: @unchecked Sendable {
    public static let version = "0.1.0"

    public let events: AsyncStream<ACPSessionUpdate>
    private let eventsContinuation: AsyncStream<ACPSessionUpdate>.Continuation
    private let connection: ACPConnection

    public convenience init(launch: ACPLaunchConfiguration, host: ACPHostRouter = ACPHostRouter()) throws {
        let transport = try StdioACPTransport(
            executableURL: launch.executableURL,
            arguments: launch.arguments,
            workingDirectory: launch.workingDirectory,
            extraEnvironment: launch.environment
        )
        self.init(transport: transport, host: host)
    }

    /// Transport seam: any `ACPMessageTransport` (stdio today, something else
    /// later) plugs in without touching call sites, and keeps the host loop
    /// testable without spawning a child.
    public init(transport: ACPMessageTransport, host: ACPHostRouter = ACPHostRouter()) {
        var continuation: AsyncStream<ACPSessionUpdate>.Continuation!
        let stream = AsyncStream<ACPSessionUpdate>(bufferingPolicy: .unbounded) {
            continuation = $0
        }
        self.events = stream
        self.eventsContinuation = continuation
        self.connection = ACPConnection(
            transport: transport,
            endpoint: ACPEventForwardingEndpoint(base: host, consume: host.updateHandler, continuation: continuation)
        )
    }

    public func start(clientInfo: ACPClientInfo = .adby) async throws -> ACPInitializeResult {
        await connection.start()
        return try await initialize(clientInfo: clientInfo)
    }

    public func initialize(clientInfo: ACPClientInfo = .adby) async throws -> ACPInitializeResult {
        var info: [String: JSONValue] = [
            "name": .string(clientInfo.name),
            "version": .string(clientInfo.version)
        ]
        if let title = clientInfo.title { info["title"] = .string(title) }
        let params: JSONValue = .object([
            "protocolVersion": .number(Double(ACPProtocol.version)),
            "clientCapabilities": .object([
                "fs": .object(["readTextFile": .bool(true), "writeTextFile": .bool(true)]),
                // Advertise the extension so agents that support it return
                // `_meta.terminal-auth` (an actionable login command).
                "_meta": .object(["terminal-auth": .bool(true)]),
                "terminal": .bool(false)
            ]),
            "clientInfo": .object(info)
        ])
        return try await connection.request("initialize", params: params).decode(ACPInitializeResult.self)
    }

    public func newSession(cwd: URL, mcpServers: [ACPMCPServer] = []) async throws -> ACPSessionInfo {
        let params: JSONValue = .object([
            "cwd": .string(cwd.path),
            "mcpServers": .array(mcpServers.map(\.json))
        ])
        return try ACPSessionInfo(json: try await connection.request("session/new", params: params))
    }

    public func loadSession(
        sessionId: String,
        cwd: URL,
        mcpServers: [ACPMCPServer] = []
    ) async throws -> ACPSessionInfo {
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "cwd": .string(cwd.path),
            "mcpServers": .array(mcpServers.map(\.json))
        ])
        return try ACPSessionInfo(
            json: try await connection.request("session/load", params: params),
            fallbackSessionId: sessionId
        )
    }

    /// Creates a new session whose history is copied from `sessionId`.
    public func forkSession(
        sessionId: String,
        cwd: URL,
        mcpServers: [ACPMCPServer] = []
    ) async throws -> ACPSessionInfo {
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "cwd": .string(cwd.path),
            "mcpServers": .array(mcpServers.map(\.json))
        ])
        return try ACPSessionInfo(json: try await connection.request("session/fork", params: params))
    }

    /// Reattaches an existing session without replaying it through `session/load`.
    public func resumeSession(
        sessionId: String,
        cwd: URL,
        mcpServers: [ACPMCPServer] = []
    ) async throws -> ACPSessionInfo {
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "cwd": .string(cwd.path),
            "mcpServers": .array(mcpServers.map(\.json))
        ])
        return try ACPSessionInfo(
            json: try await connection.request("session/resume", params: params),
            fallbackSessionId: sessionId
        )
    }

    /// Completes an advertised auth method that does not need a terminal.
    public func authenticate(methodId: String) async throws {
        _ = try await connection.request(
            "authenticate", params: .object(["methodId": .string(methodId)])
        )
    }

    public func listSessions(cwd: URL? = nil, cursor: String? = nil) async throws -> JSONValue {
        var params: [String: JSONValue] = [:]
        if let cwd { params["cwd"] = .string(cwd.path) }
        if let cursor { params["cursor"] = .string(cursor) }
        return try await connection.request("session/list", params: .object(params))
    }

    public func prompt(sessionId: String, blocks: [ACPContentBlock]) async throws -> ACPPromptResult {
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "prompt": .array(blocks.map(\.json))
        ])
        return ACPPromptResult(json: try await connection.request("session/prompt", params: params))
    }

    public func cancel(sessionId: String) async throws {
        try await connection.notify("session/cancel", params: .object(["sessionId": .string(sessionId)]))
    }

    public func setMode(sessionId: String, modeId: String) async throws -> JSONValue {
        let params: JSONValue = .object(["sessionId": .string(sessionId), "modeId": .string(modeId)])
        return try await connection.request("session/set_mode", params: params)
    }

    public func setModel(sessionId: String, modelId: String) async throws -> JSONValue {
        let params: JSONValue = .object(["sessionId": .string(sessionId), "modelId": .string(modelId)])
        return try await connection.request("session/set_model", params: params)
    }

    /// Preferred over `setMode`/`setModel` when the agent advertises
    /// `configOptions`: the response contains the refreshed model + mode lists.
    public func setConfigOption(
        sessionId: String,
        configId: String,
        value: String
    ) async throws -> [ACPSessionConfigOption] {
        let params: JSONValue = .object([
            "sessionId": .string(sessionId),
            "configId": .string(configId),
            "value": .string(value)
        ])
        let result = try await connection.request("session/set_config_option", params: params)
        return ACPSessionConfigOption.parse(result["configOptions"])
    }

    /// Protocol-level switch that works for any ACP agent: prefers the
    /// `configOptions` extension and falls back to `session/set_model` /
    /// `session/set_mode` when the agent does not implement it.
    public func setSessionOption(
        sessionId: String,
        configId: String,
        value: String
    ) async throws -> [ACPSessionConfigOption] {
        do {
            return try await setConfigOption(sessionId: sessionId, configId: configId, value: value)
        } catch let error as ACPRPCError where error.code == -32601 || error.code == -32602 {
            switch configId {
            case "model":
                _ = try await setModel(sessionId: sessionId, modelId: value)
            case "mode":
                _ = try await setMode(sessionId: sessionId, modeId: value)
            default:
                throw error
            }
            return []
        }
    }

    public func close() async {
        await connection.close()
        eventsContinuation.finish()
    }
}
