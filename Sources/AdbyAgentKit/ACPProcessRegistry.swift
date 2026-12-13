import Foundation

/// Live ACP child processes, so quitting Adby can terminate them even when a
/// window's `onDisappear` never runs. The registry holds transports weakly; the
/// owner is still `ACPAgentClient`.
public enum ACPProcessRegistry {
    private static let lock = NSLock()
    private final class WeakBox {
        weak var transport: StdioACPTransport?
        init(_ transport: StdioACPTransport) { self.transport = transport }
    }
    private static var transports: [ObjectIdentifier: WeakBox] = [:]

    static func register(_ transport: StdioACPTransport) {
        lock.lock()
        transports[ObjectIdentifier(transport)] = WeakBox(transport)
        lock.unlock()
    }

    static func unregister(_ transport: StdioACPTransport) {
        lock.lock()
        transports.removeValue(forKey: ObjectIdentifier(transport))
        lock.unlock()
    }

    public static var liveCount: Int {
        lock.lock(); defer { lock.unlock() }
        transports = transports.filter { $0.value.transport != nil }
        return transports.count
    }

    /// Synchronous so it can run from `applicationWillTerminate`.
    public static func terminateAll() {
        lock.lock()
        let live = transports.values.compactMap(\.transport)
        transports.removeAll()
        lock.unlock()
        for transport in live {
            transport.terminate()
        }
    }
}
