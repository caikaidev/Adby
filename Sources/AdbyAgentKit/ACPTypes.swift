import Foundation

public struct ACPImplementation: Decodable, Sendable, Equatable {
    public var name: String
    public var title: String?
    public var version: String
}

public struct ACPAuthMethod: Decodable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var description: String?
    /// `_meta.terminal-auth` is how an agent tells the client which command
    /// completes login. Keep it lossless: the command may use agent-specific
    /// branding that the client has to translate.
    public var meta: JSONValue?

    private enum CodingKeys: String, CodingKey {
        case id, name, description
        case meta = "_meta"
    }

    /// The command an editor should run to finish an interactive login.
    public var terminalAuth: (command: String, args: [String], label: String?)? {
        guard let auth = meta?["terminal-auth"] else { return nil }
        guard let command = auth["command"]?.stringValue else { return nil }
        return (command, auth["args"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                auth["label"]?.stringValue)
    }
}

public struct ACPAgentCapabilities: Decodable, Sendable {
    public struct PromptCapabilities: Decodable, Sendable, Equatable {
        public var image: Bool?
        public var audio: Bool?
        public var embeddedContext: Bool?
    }

    public struct MCPCapabilities: Decodable, Sendable, Equatable {
        public var http: Bool?
        public var sse: Bool?
    }

    /// Capability payloads are empty objects, so presence is the signal.
    public struct SessionCapabilities: Decodable, Sendable, Equatable {
        public var fork: JSONValue?
        public var list: JSONValue?
        public var resume: JSONValue?
        public var close: JSONValue?

        public var supportsFork: Bool { fork != nil }
        public var supportsList: Bool { list != nil }
        public var supportsResume: Bool { resume != nil }
        /// Not advertised by every agent implementation.
        public var supportsClose: Bool { close != nil }
    }

    public var loadSession: Bool?
    public var promptCapabilities: PromptCapabilities?
    public var mcpCapabilities: MCPCapabilities?
    public var sessionCapabilities: SessionCapabilities?

    public var supportsLoadSession: Bool { loadSession ?? false }
}

public struct ACPInitializeResult: Decodable, Sendable {
    public var protocolVersion: Int
    public var agentCapabilities: ACPAgentCapabilities
    public var authMethods: [ACPAuthMethod]?
    public var agentInfo: ACPImplementation?
}

public struct ACPSessionInfo: Sendable, Equatable {
    public var sessionId: String
    public var models: JSONValue?
    public var modes: JSONValue?
    public var configOptions: JSONValue?
    public var raw: JSONValue

    public init(json: JSONValue, fallbackSessionId: String? = nil) throws {
        if let sessionId = json["sessionId"]?.stringValue {
            self.sessionId = sessionId
        } else if let fallbackSessionId {
            self.sessionId = fallbackSessionId
        } else {
            throw ACPConnectionError.malformedResponse("session missing sessionId")
        }
        self.models = json["models"]
        self.modes = json["modes"]
        self.configOptions = json["configOptions"]
        self.raw = json
    }

    /// Agents that advertise the newer `configOptions` extension get those; plain
    /// ACP agents expose `models` / `modes` instead, which we adapt to the same
    /// picker shape so the UI does not depend on one implementation.
    public var configChoices: [ACPSessionConfigOption] {
        let explicit = ACPSessionConfigOption.parse(configOptions)
        if !explicit.isEmpty { return explicit }
        var derived: [ACPSessionConfigOption] = []
        if let models = models?.objectValue,
           let available = models["availableModels"]?.arrayValue {
            let choices = available.compactMap { value -> ACPSessionConfigOption.Choice? in
                guard let id = value["modelId"]?.stringValue else { return nil }
                return .init(
                    value: id,
                    name: value["name"]?.stringValue ?? id,
                    description: value["description"]?.stringValue
                )
            }
            if !choices.isEmpty {
                derived.append(ACPSessionConfigOption(
                    id: "model",
                    name: "Model",
                    category: "model",
                    currentValue: models["currentModelId"]?.stringValue,
                    choices: choices
                ))
            }
        }
        if let modes = modes?.objectValue,
           let available = modes["availableModes"]?.arrayValue {
            let choices = available.compactMap { value -> ACPSessionConfigOption.Choice? in
                guard let id = value["id"]?.stringValue else { return nil }
                return .init(
                    value: id,
                    name: value["name"]?.stringValue ?? id,
                    description: value["description"]?.stringValue
                )
            }
            if !choices.isEmpty {
                derived.append(ACPSessionConfigOption(
                    id: "mode",
                    name: "Session Mode",
                    category: "mode",
                    currentValue: modes["currentModeId"]?.stringValue,
                    choices: choices
                ))
            }
        }
        return derived
    }
}

public struct ACPPromptResult: Sendable, Equatable {
    public var stopReason: String
    public var raw: JSONValue

    public init(json: JSONValue) {
        self.stopReason = json["stopReason"]?.stringValue ?? "end_turn"
        self.raw = json
    }
}

public enum ACPContentBlock: Sendable, Equatable {
    case text(String)
    case image(data: String, mimeType: String)
    case resourceLink(uri: String, name: String)
    case resource(uri: String, mimeType: String?, text: String?)

    public var json: JSONValue {
        switch self {
        case .text(let text):
            return .object(["type": .string("text"), "text": .string(text)])
        case .image(let data, let mimeType):
            return .object(["type": .string("image"), "data": .string(data), "mimeType": .string(mimeType)])
        case .resourceLink(let uri, let name):
            return .object(["type": .string("resource_link"), "uri": .string(uri), "name": .string(name)])
        case .resource(let uri, let mimeType, let text):
            var resource: [String: JSONValue] = ["uri": .string(uri)]
            if let mimeType { resource["mimeType"] = .string(mimeType) }
            if let text { resource["text"] = .string(text) }
            return .object(["type": .string("resource"), "resource": .object(resource)])
        }
    }
}

public enum ACPMCPServer: Sendable, Equatable {
    case stdio(name: String, command: String, args: [String] = [], env: [String: String] = [:])
    case http(name: String, url: String, headers: [String: String] = [:])
    case sse(name: String, url: String, headers: [String: String] = [:])

    public var json: JSONValue {
        switch self {
        case .stdio(let name, let command, let args, let env):
            return .object([
                "name": .string(name),
                "command": .string(command),
                "args": .array(args.map(JSONValue.string)),
                "env": .array(env.map { .object(["name": .string($0.key), "value": .string($0.value)]) })
            ])
        case .http(let name, let url, let headers):
            return .object([
                "type": .string("http"),
                "name": .string(name),
                "url": .string(url),
                "headers": .array(headers.map { .object(["name": .string($0.key), "value": .string($0.value)]) })
            ])
        case .sse(let name, let url, let headers):
            return .object([
                "type": .string("sse"),
                "name": .string(name),
                "url": .string(url),
                "headers": .array(headers.map { .object(["name": .string($0.key), "value": .string($0.value)]) })
            ])
        }
    }
}

public struct ACPPermissionOption: Sendable, Equatable {
    public static let allowOnce = "allow_once"
    public static let allowAlways = "allow_always"
    public static let rejectOnce = "reject_once"
    public static let rejectAlways = "reject_always"

    public var optionId: String
    public var name: String
    public var kind: String
}

public struct ACPPermissionRequest: Sendable, Equatable {
    public var sessionId: String
    public var toolCall: JSONValue?
    public var options: [ACPPermissionOption]

    public init(json: JSONValue) throws {
        guard let sessionId = json["sessionId"]?.stringValue else {
            throw ACPConnectionError.malformedResponse("session/request_permission missing sessionId")
        }
        self.sessionId = sessionId
        self.toolCall = json["toolCall"]
        self.options = (json["options"]?.arrayValue ?? []).compactMap { value in
            guard let optionId = value["optionId"]?.stringValue,
                  let name = value["name"]?.stringValue,
                  let kind = value["kind"]?.stringValue else { return nil }
            return ACPPermissionOption(optionId: optionId, name: name, kind: kind)
        }
    }

    public func option(kind: String) -> ACPPermissionOption? {
        options.first { $0.kind == kind }
    }

    /// Safe default: pick a reject option, else cancel the request.
    public var rejection: ACPPermissionDecision {
        guard let option = option(kind: ACPPermissionOption.rejectOnce) ?? option(kind: ACPPermissionOption.rejectAlways) else {
            return .cancelled
        }
        return .selected(option.optionId)
    }
}

public enum ACPPermissionDecision: Sendable, Equatable {
    case selected(String)
    case cancelled

    public var json: JSONValue {
        switch self {
        case .selected(let optionId):
            return .object([
                "outcome": .object(["outcome": .string("selected"), "optionId": .string(optionId)])
            ])
        case .cancelled:
            return .object(["outcome": .object(["outcome": .string("cancelled")])])
        }
    }
}

/// Agent asking the client for an editor buffer / file read.
public struct ACPReadFileRequest: Sendable, Equatable {
    public var sessionId: String
    public var path: String
    public var line: Int?
    public var limit: Int?

    public init(json: JSONValue) throws {
        guard let sessionId = json["sessionId"]?.stringValue,
              let path = json["path"]?.stringValue else {
            throw ACPConnectionError.malformedResponse("fs/read_text_file missing sessionId or path")
        }
        self.sessionId = sessionId
        self.path = path
        self.line = json["line"]?.intValue
        self.limit = json["limit"]?.intValue
    }
}

public struct ACPReadFileResult: Sendable, Equatable {
    public var content: String

    public var json: JSONValue { .object(["content": .string(content)]) }
}

public struct ACPWriteFileRequest: Sendable, Equatable {    public var sessionId: String
    public var path: String
    public var content: String

    public init(json: JSONValue) throws {
        guard let sessionId = json["sessionId"]?.stringValue,
              let path = json["path"]?.stringValue,
              let content = json["content"]?.stringValue else {
            throw ACPConnectionError.malformedResponse("fs/write_text_file missing sessionId, path or content")
        }
        self.sessionId = sessionId
        self.path = path
        self.content = content
    }
}

/// One plan checklist row from `plan` updates (also used by `todowrite`).
public struct ACPPlanEntry: Sendable, Equatable, Identifiable {
    public var content: String
    public var priority: String
    public var status: String
    /// Stable within one update; the agent does not send an id.
    public var id: String { "\(status)|\(content)" }

    public init(content: String, priority: String = "medium", status: String = "pending") {
        self.content = content
        self.priority = priority
        self.status = status
    }

    public init?(json: JSONValue) {
        guard let content = json["content"]?.stringValue else { return nil }
        self.content = content
        self.priority = json["priority"]?.stringValue ?? "medium"
        self.status = json["status"]?.stringValue ?? "pending"
    }

    public static func parse(_ json: JSONValue?) -> [ACPPlanEntry] {
        (json?.arrayValue ?? []).compactMap(ACPPlanEntry.init(json:))
    }
}

/// A command advertised by `available_commands_update`.
public struct ACPAvailableCommand: Sendable, Equatable, Identifiable {
    public var name: String
    public var description: String

    public var id: String { name }

    public init(name: String, description: String = "") {
        self.name = name
        self.description = description
    }

    public init?(json: JSONValue) {
        guard let name = json["name"]?.stringValue else { return nil }
        self.name = name
        self.description = json["description"]?.stringValue ?? ""
    }

    public static func parse(_ json: JSONValue?) -> [ACPAvailableCommand] {
        (json?.arrayValue ?? []).compactMap(ACPAvailableCommand.init(json:))
    }
}

/// Rich body of a tool call. logsCode sends text output and file diffs; other
/// agents may use the same envelope for terminal snapshots.
public struct ACPToolCallContent: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case text, diff, resource, unknown
    }

    public var kind: Kind
    public var text: String?
    public var path: String?
    public var oldText: String?
    public var newText: String?
    public var resourceURI: String?
    public var resourceMimeType: String?

    public init?(json: JSONValue) {
        // Two wire shapes: `{type:"content", content:{type:"text"...}}` for
        // generic content, and `{type:"diff", path, oldText, newText}`.
        let body = json["type"]?.stringValue == "content" ? (json["content"] ?? json) : json
        switch body["type"]?.stringValue {
        case "text":
            guard let text = body["text"]?.stringValue else { return nil }
            self.kind = .text
            self.text = text
        case "diff":
            guard let path = body["path"]?.stringValue else { return nil }
            self.kind = .diff
            self.path = path
            self.oldText = body["oldText"]?.stringValue
            self.newText = body["newText"]?.stringValue
        case "resource_link", "resource":
            let resource = body["resource"] ?? body
            guard let uri = resource["uri"]?.stringValue else { return nil }
            self.kind = .resource
            self.resourceURI = uri
            self.resourceMimeType = resource["mimeType"]?.stringValue
            self.text = resource["text"]?.stringValue
        default:
            let type = body["type"]?.stringValue
            guard type != nil else { return nil }
            self.kind = .unknown
        }
    }

    public static func parse(_ json: JSONValue?) -> [ACPToolCallContent] {
        (json?.arrayValue ?? []).compactMap(ACPToolCallContent.init(json:))
    }
}

public struct ACPToolCallLocation: Sendable, Equatable {
    public var path: String
    public var line: Int?

    public init?(json: JSONValue) {
        guard let path = json["path"]?.stringValue else { return nil }
        self.path = path
        self.line = json["line"]?.intValue
    }

    public static func parse(_ json: JSONValue?) -> [ACPToolCallLocation] {
        (json?.arrayValue ?? []).compactMap(ACPToolCallLocation.init(json:))
    }
}

/// Normalised tool call, shared by the first `tool_call` and later updates.
public struct ACPToolCall: Sendable, Equatable {
    public var toolCallId: String
    public var title: String
    public var kind: String
    public var status: String
    public var rawInput: JSONValue?
    public var content: [ACPToolCallContent]
    public var locations: [ACPToolCallLocation]

    public init?(json: JSONValue) {
        guard let toolCallId = json["toolCallId"]?.stringValue else { return nil }
        self.toolCallId = toolCallId
        self.title = json["title"]?.stringValue ?? json["kind"]?.stringValue ?? "Tool call"
        self.kind = json["kind"]?.stringValue ?? "other"
        self.status = json["status"]?.stringValue ?? ""
        self.rawInput = json["rawInput"]
        self.content = ACPToolCallContent.parse(json["content"])
        self.locations = ACPToolCallLocation.parse(json["locations"])
    }

    public var command: String? {
        rawInput?["command"]?.stringValue
    }

    public var isFinished: Bool {
        status == "completed" || status == "failed" || status == "cancelled"
    }
}

public struct ACPUsage: Sendable, Equatable {
    public var used: Int
    public var size: Int
    public var costAmount: Double?
    public var costCurrency: String?

    public init(json: JSONValue) {
        self.used = json["used"]?.intValue ?? 0
        self.size = json["size"]?.intValue ?? 0
        self.costAmount = json["cost"]?["amount"]?.doubleValue
        self.costCurrency = json["cost"]?["currency"]?.stringValue
    }
}

/// One `session/update` notification; keeps unknown updates lossless.
public struct ACPSessionUpdate: Sendable, Equatable {
    public var sessionId: String
    public var kind: String
    public var payload: JSONValue
    public var messageText: String?

    public init?(params: JSONValue) {
        guard let sessionId = params["sessionId"]?.stringValue,
              let update = params["update"],
              let kind = update["sessionUpdate"]?.stringValue else { return nil }
        self.sessionId = sessionId
        self.kind = kind
        self.payload = update
        self.messageText = update["content"]?["text"]?.stringValue
    }

    public var planEntries: [ACPPlanEntry] {
        kind == "plan" ? ACPPlanEntry.parse(payload["entries"]) : []
    }

    public var availableCommands: [ACPAvailableCommand] {
        kind == "available_commands_update" ? ACPAvailableCommand.parse(payload["availableCommands"]) : []
    }

    public var usage: ACPUsage? {
        kind == "usage_update" ? ACPUsage(json: payload) : nil
    }

    public var sessionTitle: String? {
        kind == "session_info_update" ? payload["title"]?.stringValue : nil
    }
}

/// One select control advertised by `session/new` (model, mode, thought level…).
public struct ACPSessionConfigOption: Sendable, Equatable, Identifiable {
    public struct Choice: Sendable, Equatable, Identifiable {
        public var value: String
        public var name: String
        public var description: String?

        public var id: String { value }
    }

    public var id: String
    public var name: String
    public var category: String?
    public var currentValue: String?
    public var choices: [Choice]

    public init(
        id: String,
        name: String,
        category: String? = nil,
        currentValue: String? = nil,
        choices: [Choice]
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.currentValue = currentValue
        self.choices = choices
    }

    public init?(json: JSONValue) {
        guard let id = json["id"]?.stringValue else { return nil }
        self.id = id
        self.name = json["name"]?.stringValue ?? id
        self.category = json["category"]?.stringValue
        self.currentValue = json["currentValue"]?.stringValue
        self.choices = (json["options"]?.arrayValue ?? []).flatMap { entry -> [Choice] in
            if let nested = entry["options"]?.arrayValue {
                return nested.compactMap(Self.choice)
            }
            return Self.choice(entry).map { [$0] } ?? []
        }
    }

    public static func parse(_ json: JSONValue?) -> [ACPSessionConfigOption] {
        (json?.arrayValue ?? []).compactMap(ACPSessionConfigOption.init(json:))
    }

    public func withCurrentValue(_ value: String) -> ACPSessionConfigOption {
        var copy = self
        copy.currentValue = value
        return copy
    }

    private static func choice(_ json: JSONValue) -> Choice? {
        guard let value = json["value"]?.stringValue else { return nil }
        return Choice(
            value: value,
            name: json["name"]?.stringValue ?? value,
            description: json["description"]?.stringValue
        )
    }
}

/// One entry of `session/list`; used by the window's `/sessions` picker.
public struct ACPSessionSummary: Sendable, Equatable, Identifiable {
    public var sessionId: String
    public var cwd: String
    public var title: String?
    public var updatedAt: String?

    public var id: String { sessionId }

    public init?(json: JSONValue) {
        guard let sessionId = json["sessionId"]?.stringValue else { return nil }
        self.sessionId = sessionId
        self.cwd = json["cwd"]?.stringValue ?? ""
        self.title = json["title"]?.stringValue
        self.updatedAt = json["updatedAt"]?.stringValue
    }

    public static func parse(_ json: JSONValue) -> [ACPSessionSummary] {
        (json["sessions"]?.arrayValue ?? []).compactMap(ACPSessionSummary.init(json:))
    }
}
