import Foundation

/// Newline-delimited JSON, the framing used by ACP agents over stdio.
public enum NDJSON {
    public static func encode(_ value: JSONValue) throws -> Data {
        var data = try JSONEncoder().encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode(_ line: String) throws -> JSONValue? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8))
    }
}

/// One JSON-RPC peer. `messages()` may be consumed once; `send` is serialized.
public protocol ACPMessageTransport: Sendable {
    func send(_ message: JSONValue) async throws
    func messages() -> AsyncThrowingStream<JSONValue, Error>
    func close() async
}

/// Launches an ACP agent as a child process and speaks NDJSON over its stdio.
public final class StdioACPTransport: ACPMessageTransport, @unchecked Sendable {
    private let process: Process
    private let writer: FileHandle
    private let reader: FileHandle
    private let writeLock = NSLock()
    private var isClosed = false

    public init(
        executableURL: URL,
        arguments: [String],
        workingDirectory: URL? = nil,
        extraEnvironment: [String: String] = [:]
    ) throws {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory

        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extraEnvironment { environment[key] = value }
        if extraEnvironment["ADBY_DEVICE_SERIAL"] != nil {
            environment["ANDROID_SERIAL"] = extraEnvironment["ANDROID_SERIAL"]
        }
        process.environment = environment

        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        try process.run()
        self.process = process
        self.writer = input.fileHandleForWriting
        self.reader = output.fileHandleForReading
        ACPProcessRegistry.register(self)
    }

    public var processIdentifier: Int32 { process.processIdentifier }

    public func send(_ message: JSONValue) async throws {
        let data = try NDJSON.encode(message)
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !isClosed else { throw ACPConnectionError.closed }
        guard process.isRunning else { throw ACPConnectionError.closed }
        do {
            try writer.write(contentsOf: data)
        } catch {
            throw ACPConnectionError.transport(error.localizedDescription)
        }
    }

    public func messages() -> AsyncThrowingStream<JSONValue, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [reader] in
                do {
                    #if os(Linux)
                    var pending = Data()
                    while !Task.isCancelled {
                        let data = reader.availableData
                        if data.isEmpty { break }
                        pending.append(data)
                        while let end = pending.firstIndex(of: 10) {
                            let line = String(decoding: pending[..<end], as: UTF8.self)
                            pending.removeSubrange(...end)
                            if let value = try NDJSON.decode(line) { continuation.yield(value) }
                        }
                    }
                    if !pending.isEmpty, let value = try NDJSON.decode(String(decoding: pending, as: UTF8.self)) {
                        continuation.yield(value)
                    }
                    #else
                    for try await line in reader.bytes.lines {
                        if let value = try NDJSON.decode(line) {
                            continuation.yield(value)
                        }
                    }
                    #endif
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: ACPConnectionError.transport(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func close() async {
        terminate()
    }

    /// Synchronous teardown used by `ACPProcessRegistry.terminateAll()`; closing
    /// stdin is also what makes the agent's stdio loop exit on its own.
    public func terminate() {
        writeLock.lock()
        let alreadyClosed = isClosed
        isClosed = true
        writeLock.unlock()
        guard !alreadyClosed else { return }
        try? writer.close()
        if process.isRunning { process.terminate() }
        ACPProcessRegistry.unregister(self)
    }

    deinit {
        terminate()
    }
}
