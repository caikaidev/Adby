import Foundation

/// Requests the agent may send to us. Notifications are fire-and-forget.
public protocol ACPClientEndpoint: Sendable {
    func handleRequest(method: String, params: JSONValue) async throws -> JSONValue
    func handleNotification(method: String, params: JSONValue) async
}

public extension ACPClientEndpoint {
    func handleNotification(method: String, params: JSONValue) async {}
}

/// JSON-RPC peer with request/response correlation over an `ACPMessageTransport`.
public actor ACPConnection {
    private let transport: ACPMessageTransport
    private let endpoint: ACPClientEndpoint
    private var nextID = 1
    private var pending: [ACPRequestID: CheckedContinuation<JSONValue, Error>] = [:]
    private var deadlines: [ACPRequestID: Task<Void, Never>] = [:]
    private var reader: Task<Void, Never>?
    private var isClosed = false

    public init(transport: ACPMessageTransport, endpoint: ACPClientEndpoint) {
        self.transport = transport
        self.endpoint = endpoint
    }

    public func start() {
        guard reader == nil, !isClosed else { return }
        reader = Task { [transport] in
            do {
                for try await message in transport.messages() {
                    await self.dispatch(message)
                }
                await self.finish(ACPConnectionError.closed)
            } catch let error as ACPConnectionError {
                await self.finish(error)
            } catch {
                await self.finish(ACPConnectionError.transport(error.localizedDescription))
            }
        }
    }

    public func request(_ method: String, params: JSONValue = .object([:])) async throws -> JSONValue {
        guard !isClosed else { throw ACPConnectionError.closed }
        let id = ACPRequestID.number(nextID)
        nextID += 1
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                if method != "session/prompt" {
                    deadlines[id] = Task {
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                        self.reject(id, ACPConnectionError.transport("\(method) timed out"))
                    }
                }
                Task { [transport] in
                    guard self.pending[id] != nil else { return }
                    do {
                        try await transport.send(ACPWire.request(id: id, method: method, params: params))
                    } catch {
                        self.reject(id, error)
                    }
                }
            }
        } onCancel: {
            Task { await self.reject(id, CancellationError()) }
        }
    }

    public func notify(_ method: String, params: JSONValue = .object([:])) async throws {
        guard !isClosed else { throw ACPConnectionError.closed }
        try await transport.send(ACPWire.notification(method: method, params: params))
    }

    public func close() async {
        guard !isClosed else { return }
        finish(ACPConnectionError.closed)
        reader?.cancel()
        await transport.close()
    }

    private func dispatch(_ value: JSONValue) async {
        guard let message = ACPIncomingMessage.parse(value) else { return }
        switch message {
        case .response(let id, let result):
            resolve(id, result ?? .null)
        case .error(let id, let error):
            reject(id, error)
        case .notification(let method, let params):
            await endpoint.handleNotification(method: method, params: params)
        case .request(let id, let method, let params):
            Task {
                do {
                    let result = try await endpoint.handleRequest(method: method, params: params)
                    try await transport.send(ACPWire.result(id: id, result: result))
                } catch {
                    let error = (error as? ACPRPCError) ?? .internalError(error.localizedDescription)
                    try? await transport.send(ACPWire.error(id: id, error: error))
                }
            }
        }
    }

    private func resolve(_ id: ACPRequestID, _ value: JSONValue) {
        deadlines.removeValue(forKey: id)?.cancel()
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(returning: value)
    }

    private func reject(_ id: ACPRequestID, _ error: Error) {
        deadlines.removeValue(forKey: id)?.cancel()
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: error)
    }

    private func finish(_ error: Error) {
        guard !isClosed else { return }
        isClosed = true
        let continuations = pending
        deadlines.values.forEach { $0.cancel() }
        deadlines.removeAll()
        pending.removeAll()
        for (_, continuation) in continuations {
            continuation.resume(throwing: error)
        }
    }
}
