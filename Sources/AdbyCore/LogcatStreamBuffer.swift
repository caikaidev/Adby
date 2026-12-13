import Foundation

/// A bounded, thread-safe handoff between the high-volume ADB stdout pipe and the UI.
/// ADB reads are never dispatched individually to the main thread. Partial UTF-8
/// sequences are kept as bytes until the newline is received.
public final class LogcatStreamBuffer {
    public struct Batch {
        public let lines: [String]
        /// Lines discarded while keeping the UI responsive. Includes overflow
        /// and lines older than the most recent `maxLines` at drain time.
        public let dropped: Int
    }

    private let lock = NSLock()
    private let maxBufferedLines: Int
    private var partial = Data()
    private var lines: [String] = []
    private var droppedLines = 0
    private let maxLineBytes = 65_536

    public init(maxBufferedLines: Int = 5_000) {
        self.maxBufferedLines = max(1, maxBufferedLines)
    }

    public func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        partial.append(data)
        let fragments = partial.split(separator: 0x0A, omittingEmptySubsequences: false)
        if fragments.count > 1 {
            lines.append(contentsOf: fragments.dropLast().map { String(decoding: $0, as: UTF8.self) })
            partial = Data(fragments.last ?? Data())
        }
        if partial.count > maxLineBytes {
            partial.removeAll(keepingCapacity: true)
            droppedLines += 1
        }
        if lines.count > maxBufferedLines {
            let excess = lines.count - maxBufferedLines
            lines.removeFirst(excess)
            droppedLines += excess
        }
    }

    /// Returns the newest lines. If ADB produces more than the UI can render,
    /// we prefer current output over an ever-growing rendering backlog.
    public func drainLatest(maxLines: Int) -> Batch {
        lock.lock()
        defer { lock.unlock() }
        let limit = max(1, maxLines)
        let overflow = max(0, lines.count - limit)
        let result = Array(lines.suffix(limit))
        lines.removeAll(keepingCapacity: true)
        let dropped = droppedLines + overflow
        droppedLines = 0
        return Batch(lines: result, dropped: dropped)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        lines.removeAll(keepingCapacity: true)
        partial.removeAll(keepingCapacity: true)
        droppedLines = 0
    }
}
