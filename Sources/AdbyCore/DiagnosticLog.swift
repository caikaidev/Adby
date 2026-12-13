import Foundation

/// Persistent diagnostic log for bug reports. Writes go through one serial
/// queue, so callers on any thread (pipe callbacks, worker queues, MainActor)
/// never block on disk I/O. Each launch writes its own file; files rotate by
/// size and old ones are pruned, so the directory stays bounded.
public final class DiagnosticLog: @unchecked Sendable {
    public enum Level: String, Sendable {
        case debug = "DEBUG", info = "INFO", warning = "WARN", error = "ERROR"
    }

    public static let shared = DiagnosticLog(directory: defaultDirectory)

    public static var defaultDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Logs/Adby", isDirectory: true)
    }

    public let directory: URL
    public var transcriptDirectory: URL { directory.appendingPathComponent("scripts", isDirectory: true) }
    public let sessionID: String

    private let maxFileBytes: Int
    private let maxLogFiles: Int
    private let maxTranscripts: Int
    private let maxMessageChars = 16_000
    private let stamp: String
    private let queue = DispatchQueue(label: "adby.diagnostic-log", qos: .utility)
    // Queue-confined state.
    private var handle: FileHandle?
    private var fileURL: URL?
    private var fileBytes = 0
    private var part = 1
    private let timeFormatter = DiagnosticLog.makeFormatter("yyyy-MM-dd HH:mm:ss.SSS")

    public init(directory: URL, maxFileBytes: Int = 4_000_000, maxLogFiles: Int = 15,
                maxTranscripts: Int = 60, now: Date = Date()) {
        self.directory = directory
        self.maxFileBytes = max(1_024, maxFileBytes)
        self.maxLogFiles = max(1, maxLogFiles)
        self.maxTranscripts = max(1, maxTranscripts)
        stamp = Self.makeFormatter("yyyyMMdd-HHmmss").string(from: now)
        sessionID = stamp + "-" + String(ProcessInfo.processInfo.processIdentifier)
    }

    /// The file currently written to (or about to be created).
    public var currentFileURL: URL {
        queue.sync { fileURL ?? directory.appendingPathComponent(fileName(part: part)) }
    }

    public func log(_ level: Level, _ category: String, _ message: String, date: Date = Date()) {
        queue.async {
            self.write(Data(self.format(level, category, message, date).utf8))
        }
    }

    public func debug(_ category: String, _ message: String) { log(.debug, category, message) }
    public func info(_ category: String, _ message: String) { log(.info, category, message) }
    public func warning(_ category: String, _ message: String) { log(.warning, category, message) }
    public func error(_ category: String, _ message: String) { log(.error, category, message) }

    /// Blocks until every queued line is on disk. Call before exporting or exiting.
    public func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    /// Opens a dedicated file for long command output (script runs), so the
    /// main log stays readable and a full transcript is still available.
    public func makeTranscript(name: String, header: String, now: Date = Date()) -> Transcript {
        let safe = String(name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }.prefix(40))
        let time = Self.makeFormatter("yyyyMMdd-HHmmss-SSS").string(from: now)
        let url = transcriptDirectory.appendingPathComponent("\(time)-\(safe.isEmpty ? "script" : safe).log")
        let transcript = Transcript(url: url, header: header)
        let dir = transcriptDirectory, keep = maxTranscripts
        queue.async { Self.prune(directory: dir, prefix: "", suffix: ".log", keep: keep) }
        return transcript
    }

    // MARK: Formatting

    func format(_ level: Level, _ category: String, _ message: String, _ date: Date) -> String {
        var body = message.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if body.count > maxMessageChars {
            body = String(body.prefix(maxMessageChars)) + "… (truncated \(body.count - maxMessageChars) chars)"
        }
        while body.hasSuffix("\n") { body.removeLast() }
        // Continuation lines are indented so every record still starts with a timestamp.
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        return "\(timeFormatter.string(from: date)) [\(level.rawValue)] [\(category)] " + lines.joined(separator: "\n    ") + "\n"
    }

    /// Keeps the head and tail of large command output for one-line summaries.
    public static func excerpt(_ text: String, limit: Int = 600) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let half = max(1, limit / 2)
        return String(trimmed.prefix(half)) + "\n… (\(trimmed.count - half * 2) chars omitted) …\n" + String(trimmed.suffix(half))
    }

    /// Shell-like rendering of a command for the log; quotes arguments that need it.
    public static func commandLine(_ command: String, _ arguments: [String]) -> String {
        ([command] + arguments).map { arg in
            let plain = !arg.isEmpty && arg.allSatisfy { $0.isLetter || $0.isNumber || "-_./:=,@+%".contains($0) }
            return plain ? arg : "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    public static func duration(since start: Date, now: Date = Date()) -> String {
        String(format: "%.2fs", now.timeIntervalSince(start))
    }

    // MARK: File handling

    private func fileName(part: Int) -> String {
        "adby-\(stamp)" + (part > 1 ? "-\(part)" : "") + ".log"
    }

    private func write(_ data: Data) {
        if handle == nil || (fileBytes > 0 && fileBytes + data.count > maxFileBytes) { openNextFile() }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            fileBytes += data.count
        } catch {
            // Disk full or file removed underneath us: reopen on the next write.
            try? handle.close()
            self.handle = nil
        }
    }

    private func openNextFile() {
        if let handle { try? handle.close(); part += 1 }
        handle = nil
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName(part: part))
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        fileBytes = Int((try? h.seekToEnd()) ?? 0)
        handle = h
        fileURL = url
        Self.prune(directory: directory, prefix: "adby-", suffix: ".log", keep: maxLogFiles)
    }

    /// Removes all but the `keep` most recently modified matching files.
    static func prune(directory: URL, prefix: String, suffix: String, keep: Int) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                                                      options: [.skipsHiddenFiles]) else { return }
        let matching = urls.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.lastPathComponent.hasSuffix(suffix) }
        guard matching.count > keep else { return }
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        let sorted = matching.sorted {
            let a = modified($0), b = modified($1)
            return a != b ? a > b : $0.lastPathComponent > $1.lastPathComponent
        }
        for url in sorted.dropFirst(keep) { try? fm.removeItem(at: url) }
    }

    static func makeFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    /// Full output of one command run, capped so a runaway build cannot fill the disk.
    public final class Transcript: @unchecked Sendable {
        public let url: URL
        private let limit: Int
        private let queue = DispatchQueue(label: "adby.diagnostic-transcript", qos: .utility)
        private var handle: FileHandle?
        private var bytes = 0
        private var truncated = false
        private var closed = false

        init(url: URL, header: String, limit: Int = 20_000_000) {
            self.url = url
            self.limit = limit
            queue.async {
                let fm = FileManager.default
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                fm.createFile(atPath: url.path, contents: Data((header.hasSuffix("\n") ? header : header + "\n").utf8))
                self.handle = try? FileHandle(forWritingTo: url)
                _ = try? self.handle?.seekToEnd()
            }
        }

        public func append(_ text: String) {
            queue.async {
                guard !self.closed, !self.truncated, let handle = self.handle else { return }
                let data = Data(text.utf8)
                if self.bytes + data.count > self.limit {
                    self.truncated = true
                    try? handle.write(contentsOf: Data("\n… (output exceeded \(self.limit / 1_000_000) MB; the rest was not recorded)\n".utf8))
                    return
                }
                try? handle.write(contentsOf: data)
                self.bytes += data.count
            }
        }

        public func close(footer: String) {
            queue.async {
                guard !self.closed else { return }
                self.closed = true
                try? self.handle?.write(contentsOf: Data(("\n" + footer + "\n").utf8))
                try? self.handle?.close()
                self.handle = nil
            }
        }

        /// Waits until queued output is written; for tests and export.
        public func flush() { queue.sync {} }
    }
}
