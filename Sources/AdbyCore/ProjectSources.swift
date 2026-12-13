#if os(macOS)
import Foundation
import Darwin

/// Shared Git file policy and bounded, cancellable source reads.
public enum ProjectSources {
    public static let maximumFileBytes = 1_048_576
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
        public init(_ message: String) { self.message = message }
    }
    public struct Hit: Hashable, Identifiable, Sendable {
        public var path: String
        public var line: Int
        public var preview: String
        public var id: String { "\(path)\u{0}\(line)" }
        public init(path: String, line: Int = 1, preview: String = "") {
            self.path = path; self.line = line; self.preview = preview
        }
    }
    public struct Results: Sendable {
        public var hits: [Hit] = []
        public var truncated = false
        public var skipped = 0
        public init() {}
    }
    public static func check(_ cancellation: CommandCancellation) throws {
        if cancellation.isCancelled { throw CancellationError() }
    }

    public static func files(roots: [String], cancellation: CommandCancellation,
                             subpaths: [String] = [], discoveredRoot: ((String) -> Void)? = nil) throws -> [String] {
        var paths = Set<String>()
        let env = ProcessInfo.processInfo.environment
        func git(_ args: [String]) throws -> (Int32, Data) {
            try check(cancellation)
            let result = CommandRunner.run("/usr/bin/git", args, environment: env, timeout: 30,
                                           cancellation: cancellation)
            try check(cancellation)
            return result
        }
        func records(_ data: Data) throws -> [String] {
            try data.split(separator: 0).map {
                guard let text = String(data: $0, encoding: .utf8) else {
                    throw Failure(L("A source path is not valid UTF-8."))
                }
                return text
            }
        }
        for raw in roots where !raw.isEmpty {
            try check(cancellation)
            let root = URL(fileURLWithPath: raw).standardizedFileURL
            discoveredRoot?(root.path)
            var prefix = ["-C", root.path]
            var temporary: URL?
            defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
            let probe = try git(prefix + ["rev-parse", "--is-inside-work-tree"])
            if probe.0 != 0 || !String(decoding: probe.1, as: UTF8.self).hasPrefix("true") {
                // Git's own ignore engine also works without a repository. Keep
                // temporary metadata outside the user's project.
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("adby-source-\(UUID())")
                temporary = folder
                let initialized = try git(["init", "--bare", "--quiet", folder.path])
                guard initialized.0 == 0 else { throw Failure(L("Unable to initialize the file ignore engine.")) }
                prefix += ["--git-dir=\(folder.path)", "--work-tree=\(root.path)"]
            }
            let selection = subpaths.isEmpty ? ["."] : subpaths.map { ":(literal)" + $0 }
            let listed = try git(prefix + ["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--"] + selection)
            guard listed.0 == 0 else { throw Failure("Unable to list source files: \(root.path)") }
            let ignored = try git(prefix + ["ls-files", "-z", "--cached", "--ignored", "--exclude-standard", "--"] + selection)
            guard ignored.0 == 0 else { throw Failure(L("Unable to read Git ignore rules.")) }
            let excluded = Set(try records(ignored.1))
            let base = root.path == "/" ? "/" : root.path + "/"
            for path in try records(listed.1) where !excluded.contains(path) {
                try check(cancellation)
                // Git emits normalized paths relative to this standardized root.
                // Avoid constructing URL/resource-value objects for every entry.
                let absolute = base + path
                var info = stat()
                guard lstat(absolute, &info) == 0 else { continue }
                // Do not follow symlinks outside the configured roots or load devices/FIFOs.
                if info.st_mode & S_IFMT == S_IFREG {
                    paths.insert(absolute)
                } else if info.st_mode & S_IFMT == S_IFDIR {
                    paths.formUnion(try files(roots: [absolute], cancellation: cancellation, discoveredRoot: discoveredRoot))
                }
            }
        }
        return paths.sorted()
    }

    public static func load(_ path: String, cancellation: CommandCancellation) throws -> String {
        let data = try loadBytes(path, cancellation: cancellation)
        guard let text = String(data: data, encoding: .utf8) else { throw Failure(L("File is not UTF-8 text.")) }
        return text
    }

    private static func loadBytes(_ path: String, cancellation: CommandCancellation) throws -> Data {
        try check(cancellation)
        // Validate the opened descriptor, not a preceding URL stat. O_NONBLOCK
        // prevents a file replaced by a FIFO from blocking cancellation.
        let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw Failure(L("Not a regular source file."))
        }
        guard info.st_size <= maximumFileBytes else {
            throw Failure(L("File exceeds the 1 MiB preview/search limit. Open externally."))
        }
        var data = Data()
        data.reserveCapacity(max(0, Int(info.st_size)))
        while true {
            try check(cancellation)
            let part = try handle.read(upToCount: 64 * 1024) ?? Data()
            if part.isEmpty { break }
            data.append(part)
            guard data.count <= maximumFileBytes else { throw Failure(L("File exceeds the 1 MiB preview/search limit.")) }
            guard !part.contains(0) else { throw Failure(L("Binary files cannot be previewed or searched.")) }
        }
        return data
    }

    /// A name match lists the file once. Content is only searched in files whose
    /// name did not match, so a file that hits both contributes one row; use
    /// Find in File (⌘F) in the preview to jump between its occurrences.
    public static func search(files: [String], query: String, limit: Int = 300,
                              cancellation: CommandCancellation,
                              onBatch: ((Results) -> Void)? = nil) throws -> Results {
        try check(cancellation)
        let files = Array(Set(files)).sorted()
        let cap = max(0, limit)
        let names = try search(files: files, query: query, content: false, limit: cap,
                                cancellation: cancellation)
        let ranked = names.hits
            .sorted { lhs, rhs in
                let left = nameRank(lhs.path, query: query), right = nameRank(rhs.path, query: query)
                if left.0 != right.0 { return left.0 < right.0 }
                if left.1 != right.1 { return left.1 < right.1 }
                return lhs.path < rhs.path
            }
        let namePaths = Set(ranked.map(\.path))
        var merged = Results()
        merged.hits = Array(ranked.prefix(cap))
        merged.truncated = names.truncated
        if !merged.hits.isEmpty { onBatch?(merged) }
        let remaining = files.filter { !namePaths.contains($0) }
        let contents = try search(files: remaining, query: query, content: true,
                                  limit: max(0, cap - merged.hits.count), cancellation: cancellation) { batch in
            var next = merged
            next.hits += batch.hits
            next.skipped = batch.skipped
            next.truncated = merged.truncated || batch.truncated
            onBatch?(next)
        }
        merged.hits += contents.hits
        merged.skipped = contents.skipped
        merged.truncated = merged.truncated || contents.truncated
        try check(cancellation)
        return merged
    }

    /// The name search ignores the extension, so `kt` does not match every
    /// Kotlin file, but the extension is still shown in the list. Lower ranks
    /// are better: exact stem, prefix match, then any containment. Shorter
    /// stems beat longer ones so the closest filename leads.
    static func nameRank(_ path: String, query: String) -> (Int, Int) {
        let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard !query.isEmpty else { return (3, 0) }
        if stem.caseInsensitiveCompare(query) == .orderedSame { return (0, stem.count) }
        if stem.range(of: query, options: [.caseInsensitive, .anchored]) != nil { return (1, stem.count) }
        if stem.localizedCaseInsensitiveContains(query) { return (2, stem.count) }
        return (3, 0)
    }

    public static func search(files: [String], query: String, content: Bool,
                              internalLookup: Bool = false, limit: Int = 300,
                              cancellation: CommandCancellation,
                              onBatch: ((Results) -> Void)? = nil) throws -> Results {
        var result = Results()
        guard !content || internalLookup || query.count >= 5 else { return result }
        let needle = Array(query.utf8)
        let asciiQuery = !needle.isEmpty && needle.allSatisfy { $0 < 128 && $0 != 10 && $0 != 13 }
        var publishedCount = 0
        var publishedAt = ProcessInfo.processInfo.systemUptime
        let cap = max(0, limit)
        func publishIfNeeded() throws {
            guard let onBatch, result.hits.count > publishedCount else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if publishedCount == 0 || result.hits.count - publishedCount >= 20 || now - publishedAt >= 0.08 {
                try check(cancellation)
                onBatch(result)
                publishedCount = result.hits.count
                publishedAt = now
                try check(cancellation)
            }
        }
        func append(_ hit: Hit) throws -> Bool {
            try check(cancellation)
            guard result.hits.count < cap else { result.truncated = true; return false }
            result.hits.append(hit)
            try publishIfNeeded()
            return true
        }
        for path in files {
            try check(cancellation)
            try publishIfNeeded()
            if !content {
                let stem = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if query.isEmpty || stem.localizedCaseInsensitiveContains(query) {
                    if try !append(Hit(path: path)) { return result }
                }
            } else {
                let data: Data
                do { data = try loadBytes(path, cancellation: cancellation) }
                catch is CancellationError { throw CancellationError() }
                catch { result.skipped += 1; continue }
                // ASCII bytes have identical Character/normalization semantics.
                // Keep CRLF and all Unicode on the original Swift matching path.
                if asciiQuery && data.allSatisfy({ $0 < 128 && $0 != 13 }) {
                    let completed = try data.withUnsafeBytes { raw -> Bool in
                        guard let base = raw.baseAddress, !raw.isEmpty else { return true }
                        return try needle.withUnsafeBytes { pattern in
                            var searchOffset = 0, cursor = 0, lineStart = 0, number = 1
                            while searchOffset < raw.count,
                                  let found = memmem(base + searchOffset, raw.count - searchOffset,
                                                     pattern.baseAddress!, pattern.count) {
                                try check(cancellation)
                                let offset = base.distance(to: found)
                                while cursor < offset {
                                    if raw[cursor] == 10 { number += 1; lineStart = cursor + 1 }
                                    cursor += 1
                                }
                                let end = memchr(found, 10, raw.count - offset).map { base.distance(to: $0) } ?? raw.count
                                let preview = String(decoding: raw[lineStart..<min(end, lineStart + 400)], as: UTF8.self)
                                if try !append(Hit(path: path, line: number, preview: preview)) { return false }
                                searchOffset = end + 1 // One result per line, including repeated/overlapping matches.
                            }
                            return true
                        }
                    }
                    if !completed { return result }
                } else {
                    guard let text = String(data: data, encoding: .utf8) else { result.skipped += 1; continue }
                    // No split/line allocations for nonmatching Unicode files.
                    guard text.contains(query) else { continue }
                    var line = 0
                    for part in text.split(separator: "\n", omittingEmptySubsequences: false) {
                        try check(cancellation)
                        line += 1
                        if part.contains(query),
                           try !append(Hit(path: path, line: line, preview: String(part.prefix(400)))) {
                            return result
                        }
                    }
                }
            }
        }
        try check(cancellation)
        return result
    }

    public static func matches(files: [String], term: PageInspection.SearchTerm,
                               limit: Int = 300, cancellation: CommandCancellation) throws -> Results {
        var result = Results()
        let expressions = try (term.fixedString ? [] : term.patterns).map { try NSRegularExpression(pattern: $0) }
        for path in files where term.globs.contains("*." + URL(fileURLWithPath: path).pathExtension) {
            try check(cancellation)
            guard let text = try? load(path, cancellation: cancellation) else { result.skipped += 1; continue }
            var number = 0
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                try check(cancellation)
                number += 1
                let value = String(line)
                let matches = term.fixedString ? term.patterns.contains { value.contains($0) } :
                    expressions.contains { $0.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil }
                if matches { result.hits.append(Hit(path: path, line: number, preview: String(value.prefix(400)))) }
                if result.hits.count > limit {
                    result.hits.removeLast(); result.truncated = true; return result
                }
            }
        }
        return result
    }
}
#endif
