import Foundation

#if os(macOS)
/// One worker and one current request. Obsolete commands see cancellation even
/// while running; a replacement cannot overlap its predecessor's cleanup.
public final class LatestWorkQueue: @unchecked Sendable {
    private let queue = DispatchQueue(label: "adby.latest-work", qos: .userInitiated)
    private let lock = NSLock()
    private var cancellation: CommandCancellation?
    private var pending: DispatchWorkItem?

    public init() {}
    deinit { cancel() }

    public func submit(delay: TimeInterval = 0.15, _ work: @escaping @Sendable (CommandCancellation) -> Void) {
        lock.lock(); defer { lock.unlock() }
        cancellation?.cancel()
        pending?.cancel()
        let token = CommandCancellation()
        let item = DispatchWorkItem {
            guard !token.isCancelled else { return }
            work(token)
        }
        cancellation = token
        pending = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancellation?.cancel()
        pending?.cancel()
        pending = nil
        cancellation = nil
    }
}
#endif
