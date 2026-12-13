#if os(macOS)
import Foundation

/// Read-only Git plumbing. No external diff/textconv helpers or optional index writes.
public enum GitChanges {
    public enum Area: String, CaseIterable, Sendable {
        case unstaged, staged, untracked, conflict
        public var title: String {
            switch self {
            case .unstaged: return L("Unstaged")
            case .staged: return L("Staged")
            case .untracked: return L("Untracked")
            case .conflict: return L("Conflicts")
            }
        }
    }
    public struct Entry: Identifiable, Equatable, Sendable {
        public let repository: String
        public let path: String
        public let area: Area
        public let status: String
        public var id: String { repository + "\0" + area.rawValue + "\0" + path }
        public var absolutePath: String { URL(fileURLWithPath: repository).appendingPathComponent(path).path }
    }
    public struct Snapshot: Sendable {
        public init() {}
        public var entries: [Entry] = []
        public var repositories: [String] = []
        public var unavailableRoots: [String] = []
    }
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: Int
        public let oldLine: Int?
        public let newLine: Int?
        public let oldText: String
        public let newText: String
        public let changed: Bool
        public let header: Bool
    }
    public struct Preview: Sendable {
        public var rows: [Row] = []
        public var notice = ""
        public init(notice: String = "") { self.notice = notice }
    }
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }
    private static let maximumOutput = 2 * 1_024 * 1_024

    private static func run(_ root: String, _ args: [String], cancellation: CommandCancellation,
                            accepting: Set<Int32> = [0]) throws -> String {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        let result = CommandRunner.run("/usr/bin/git",
            ["--no-pager", "--literal-pathspecs", "-C", root, "-c", "core.fsmonitor=false"] + args,
            environment: environment, timeout: 10, maxOutputBytes: maximumOutput, cancellation: cancellation)
        try ProjectSources.check(cancellation)
        guard accepting.contains(result.0) else {
            throw Failure(message: L("Git read failed or exceeded its time/output limit. Refresh or use an external Git tool."))
        }
        guard let text = String(data: result.1, encoding: .utf8) else {
            throw Failure(message: L("Git output is not UTF-8 text. Use an external Git tool."))
        }
        return text
    }

    public static func scan(roots: [String], cancellation: CommandCancellation) throws -> Snapshot {
        var snapshot = Snapshot()
        for root in roots {
            try ProjectSources.check(cancellation)
            let repository: String
            do {
                var output = try run(root, ["rev-parse", "--show-toplevel"], cancellation: cancellation)
                if output.hasSuffix("\n") { output.removeLast() }
                repository = output
            } catch {
                try ProjectSources.check(cancellation)
                snapshot.unavailableRoots.append(root)
                continue
            }
            guard !snapshot.repositories.contains(repository) else { continue }
            snapshot.repositories.append(repository)
            let status = try run(repository, ["status", "--porcelain=v1", "-z", "--untracked-files=all",
                                              "--no-renames", "--ignore-submodules=none"], cancellation: cancellation)
            snapshot.entries += try parseStatus(status, repository: repository)
        }
        let order = Dictionary(uniqueKeysWithValues: Area.allCases.enumerated().map { ($0.element, $0.offset) })
        snapshot.entries.sort {
            if $0.area != $1.area { return order[$0.area]! < order[$1.area]! }
            if $0.repository != $1.repository { return $0.repository < $1.repository }
            return $0.path < $1.path
        }
        return snapshot
    }

    static func parseStatus(_ text: String, repository: String) throws -> [Entry] {
        var entries: [Entry] = []
        for record in text.split(separator: "\0") {
            let chars = Array(record.prefix(3))
            guard chars.count == 3, chars[2] == " " else {
                throw Failure(message: L("Git returned an unsupported change record."))
            }
            let path = String(record.dropFirst(3))
            let pair = String(chars.prefix(2))
            if ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(pair) {
                entries.append(Entry(repository: repository, path: path, area: .conflict, status: pair))
            } else if pair == "??" {
                entries.append(Entry(repository: repository, path: path, area: .untracked, status: "?"))
            } else {
                if chars[0] != " " {
                    entries.append(Entry(repository: repository, path: path, area: .staged, status: String(chars[0])))
                }
                if chars[1] != " " {
                    entries.append(Entry(repository: repository, path: path, area: .unstaged, status: String(chars[1])))
                }
            }
        }
        return entries
    }

    public static func preview(_ entry: Entry, cancellation: CommandCancellation) throws -> Preview {
        if entry.area == .conflict {
            return Preview(notice: L("Unmerged file. Open the source to inspect conflict markers; resolve using an external Git tool."))
        }
        if entry.area == .untracked {
            let text = try ProjectSources.load(entry.absolutePath, cancellation: cancellation)
            let lines = text.components(separatedBy: "\n")
            guard lines.count <= 20_000, lines.allSatisfy({ $0.utf16.count <= 16_384 }) else {
                throw Failure(message: L("Diff is too large to preview. Use an external Git tool."))
            }
            var preview = Preview()
            for (index, line) in lines.enumerated() {
                if index == lines.count - 1 && line.isEmpty { continue }
                preview.rows.append(Row(id: index, oldLine: nil, newLine: index + 1,
                                        oldText: "", newText: String(line), changed: true, header: false))
            }
            if text.isEmpty { preview.notice = L("Empty new file.") }
            return preview
        }
        var args = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames",
                    "--diff-algorithm=histogram", "--unified=3", "--submodule=short"]
        if entry.area == .staged { args.append("--cached") }
        args += ["--", entry.path]
        return try parsePatch(run(entry.repository, args, cancellation: cancellation))
    }

    static func parsePatch(_ patch: String) throws -> Preview {
        let lines = patch.components(separatedBy: "\n")
        guard lines.count <= 20_000, lines.allSatisfy({ $0.utf16.count <= 16_384 }) else {
            throw Failure(message: L("Diff is too large to preview. Use an external Git tool."))
        }
        var preview = Preview()
        var old = 0, new = 0
        var inHunk = false
        var removed: [(Int, String)] = [], added: [(Int, String)] = []
        func append(_ left: Int?, _ right: Int?, _ a: String, _ b: String, changed: Bool, header: Bool = false) {
            preview.rows.append(Row(id: preview.rows.count, oldLine: left, newLine: right,
                                    oldText: a, newText: b, changed: changed, header: header))
        }
        func flush() {
            for i in 0..<max(removed.count, added.count) {
                append(i < removed.count ? removed[i].0 : nil, i < added.count ? added[i].0 : nil,
                       i < removed.count ? removed[i].1 : "", i < added.count ? added[i].1 : "", changed: true)
            }
            removed.removeAll(keepingCapacity: true); added.removeAll(keepingCapacity: true)
        }
        for line in lines {
            if line.hasPrefix("@@ ") {
                flush()
                let parts = line.split(separator: " ")
                guard parts.count >= 4,
                      let a = Int(parts[1].dropFirst().split(separator: ",")[0]),
                      let b = Int(parts[2].dropFirst().split(separator: ",")[0]) else {
                    throw Failure(message: L("Git returned an unsupported change record."))
                }
                old = a; new = b; inHunk = true
                append(nil, nil, String(line), "", changed: false, header: true)
            } else if inHunk, line.hasPrefix("-") {
                removed.append((old, String(line.dropFirst()))); old += 1
            } else if inHunk, line.hasPrefix("+") {
                added.append((new, String(line.dropFirst()))); new += 1
            } else if inHunk, line.hasPrefix(" ") {
                flush()
                append(old, new, String(line.dropFirst()), String(line.dropFirst()), changed: false)
                old += 1; new += 1
            } else if line.hasPrefix("\\") {
                flush()
                append(nil, nil, String(line), "", changed: false, header: true)
            } else if line.hasPrefix("Binary files") {
                preview.notice = L("Binary file changed. Use an external Git tool to compare it.")
            }
        }
        flush()
        if preview.rows.isEmpty && preview.notice.isEmpty {
            preview.notice = patch.isEmpty ? L("No diff remains. Refresh the change list.") :
                L("Metadata-only change (mode, empty file or submodule).") + "\n" + patch
        }
        return preview
    }
}
#endif
