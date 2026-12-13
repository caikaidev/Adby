import Foundation

public enum ACPProtocol {
    public static let jsonRPCVersion = "2.0"
    public static let version = 1
}

public enum ACPRequestID: Sendable, Hashable, Codable {
    case number(Int)
    case string(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "ACP id must be a number or string")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }

    init?(json: JSONValue) {
        switch json {
        case .number(let value):
            guard value.rounded() == value else { return nil }
            self = .number(Int(value))
        case .string(let value):
            self = .string(value)
        default:
            return nil
        }
    }

    var json: JSONValue {
        switch self {
        case .number(let value): return .number(Double(value))
        case .string(let value): return .string(value)
        }
    }
}

public struct ACPRPCError: Error, Sendable, Equatable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public init(json: JSONValue) {
        self.code = json["code"]?.intValue ?? -32603
        self.message = json["message"]?.stringValue ?? "Unknown ACP error"
        self.data = json["data"]
    }

    public static func methodNotFound(_ method: String) -> ACPRPCError {
        ACPRPCError(code: -32601, message: "Method not found: \(method)")
    }

    public static func internalError(_ message: String) -> ACPRPCError {
        ACPRPCError(code: -32603, message: message)
    }

    public static func invalidParams(_ message: String) -> ACPRPCError {
        ACPRPCError(code: -32602, message: message)
    }

    public var json: JSONValue {
        var object: [String: JSONValue] = ["code": .number(Double(code)), "message": .string(message)]
        if let data { object["data"] = data }
        return .object(object)
    }
}

public enum ACPConnectionError: Error, Sendable, Equatable {
    case closed
    case malformedResponse(String)
    case pathOutsideWorkspace(String)
    case transport(String)

    public var message: String {
        switch self {
        case .closed: return "ACP connection is closed"
        case .malformedResponse(let detail): return "Malformed ACP response: \(detail)"
        case .pathOutsideWorkspace(let path): return "Refusing to write outside the session workspace: \(path)"
        case .transport(let detail): return "ACP transport failed: \(detail)"
        }
    }
}

public enum ACPIncomingMessage: Sendable {
    case request(id: ACPRequestID, method: String, params: JSONValue)
    case response(id: ACPRequestID, result: JSONValue?)
    case error(id: ACPRequestID, error: ACPRPCError)
    case notification(method: String, params: JSONValue)

    public static func parse(_ value: JSONValue) -> ACPIncomingMessage? {
        guard let object = value.objectValue else { return nil }
        let id = object["id"].flatMap(ACPRequestID.init(json:))
        let method = object["method"]?.stringValue
        if let method, let id {
            return .request(id: id, method: method, params: object["params"] ?? .object([:]))
        }
        if let method {
            return .notification(method: method, params: object["params"] ?? .object([:]))
        }
        guard let id else { return nil }
        if let error = object["error"] {
            return .error(id: id, error: ACPRPCError(json: error))
        }
        return .response(id: id, result: object["result"])
    }
}

enum ACPWire {
    static func request(id: ACPRequestID, method: String, params: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string(ACPProtocol.jsonRPCVersion),
            "id": id.json,
            "method": .string(method),
            "params": params
        ])
    }

    static func notification(method: String, params: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string(ACPProtocol.jsonRPCVersion),
            "method": .string(method),
            "params": params
        ])
    }

    static func result(id: ACPRequestID, result: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string(ACPProtocol.jsonRPCVersion),
            "id": id.json,
            "result": result
        ])
    }

    static func error(id: ACPRequestID, error: ACPRPCError) -> JSONValue {
        .object([
            "jsonrpc": .string(ACPProtocol.jsonRPCVersion),
            "id": id.json,
            "error": error.json
        ])
    }
}
