#if os(macOS)
import Foundation
import Darwin

public final class CommandCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

/// Owns only children launched here. Never signals the app's or another app's group.
public final class ProcessSupervisor: @unchecked Sendable {
    public static let shared = ProcessSupervisor()
    private final class Child {
        let process: Process
        let group: pid_t?
        private let lock = NSLock()
        private var stopped = false

        init(_ process: Process) {
            self.process = process
            let pid = process.processIdentifier
            // Foundation starts a new group on macOS. Verify rather than ever
            // assuming an arbitrary child's group is safe to signal.
            let pgid = getpgid(pid)
            let exitedLeader = pgid == -1 && errno == ESRCH
            group = pid > 0 && (pgid == pid || (exitedLeader && kill(-pid, 0) == 0)) ? pid : nil
        }

        func stop() {
            lock.lock(); defer { lock.unlock() }
            guard !stopped else { return }
            stopped = true
            if let group { kill(-group, SIGTERM) }
            else if process.isRunning { process.terminate() }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.2
            while ProcessInfo.processInfo.systemUptime < deadline {
                let groupAlive = group.map { kill(-$0, 0) == 0 } ?? false
                if !process.isRunning && !groupAlive { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            if let group { kill(-group, SIGKILL) }
            else if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
    }

    private let lock = NSLock()
    private var children: [ObjectIdentifier: Child] = [:]
    private var shuttingDown = false
    public init() {}
    deinit { shutdown() }

    public func start(_ process: Process) throws {
        lock.lock(); defer { lock.unlock() }
        guard !shuttingDown else { throw CancellationError() }
        let handler = process.terminationHandler
        process.terminationHandler = { [weak self] child in
            self?.stop(child)
            handler?(child)
        }
        do {
            try process.run()
            children[ObjectIdentifier(process)] = Child(process)
        } catch {
            process.terminationHandler = handler
            throw error
        }
    }

    public func stop(_ process: Process) {
        let key = ObjectIdentifier(process)
        lock.lock()
        let child = children[key]
        lock.unlock()
        child?.stop()
        lock.lock()
        if children[key] === child { children.removeValue(forKey: key) }
        lock.unlock()
    }

    public func shutdown() {
        lock.lock()
        shuttingDown = true
        let processes = children.values.map(\.process)
        lock.unlock()
        for process in processes { stop(process) }
    }
}

/// Bounded capture, including when a descendant holds stdout open or ignores SIGTERM.
public enum CommandRunner {
    public static let timedOut: Int32 = 124
    public static let outputLimitExceeded: Int32 = 125
    public static let cancelled: Int32 = 130

    public static func run(_ command: String, _ arguments: [String], environment: [String: String],
                           timeout: TimeInterval, maxOutputBytes: Int = 64 * 1_024 * 1_024,
                           cancellation: CommandCancellation? = nil,
                           supervisor: ProcessSupervisor = .shared) -> (Int32, Data) {
        if cancellation?.isCancelled == true { return (cancelled, Data()) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.hasPrefix("/") ? command : "/usr/bin/env")
        process.arguments = command.hasPrefix("/") ? arguments : [command] + arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let deadline = ProcessInfo.processInfo.systemUptime + max(0, timeout)
        do { try supervisor.start(process) }
        catch { return (-1, Data(L("Failed to launch %@: %@", command, error.localizedDescription).utf8)) }
        try? pipe.fileHandleForWriting.close()
        defer {
            supervisor.stop(process)
            try? pipe.fileHandleForReading.close()
        }
        let fd = pipe.fileHandleForReading.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return (-1, Data()) }
        var output = Data()
        var bytes = [UInt8](repeating: 0, count: 64 * 1_024)
        var eof = false
        while true {
            if cancellation?.isCancelled == true { return (cancelled, output) }
            if ProcessInfo.processInfo.systemUptime >= deadline { return (timedOut, output) }
            if !eof {
                let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
                if count > 0 {
                    guard count <= max(0, maxOutputBytes) - output.count else {
                        return (outputLimitExceeded, Data("Command output limit exceeded".utf8))
                    }
                    output.append(contentsOf: bytes.prefix(count))
                    continue
                }
                if count == 0 { eof = true }
                else if errno != EAGAIN && errno != EINTR { return (-1, output) }
            }
            if eof && !process.isRunning { return (process.terminationStatus, output) }
            if eof { Thread.sleep(forTimeInterval: 0.01) }
            else {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
                _ = poll(&descriptor, 1, 20)
            }
        }
    }
}
#endif
