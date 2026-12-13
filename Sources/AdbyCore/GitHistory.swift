import Foundation

/// History never checks out files. Only full object names read back from Git
/// may become revisions, and filenames are passed as literal pathspecs.
public enum GitHistory {
    public struct Commit: Identifiable, Equatable, Sendable {
        public let id: String
        public let parents: [String]
        public let author: String
        public let date: Date
        public let subject: String
    }

    public struct File: Identifiable, Equatable, Sendable {
        public let status: String
        public let path: String
        public let previous: String?
        public var id: String { path }
    }

    public enum Failure: LocalizedError {
        case invalidOutput
        public var errorDescription: String? { L("Could not read the Git history.") }
    }

    public static func logArguments(limit: Int, all: Bool) -> [String] {
        ["log", "--topo-order", "--no-show-signature", "-z", "--max-count=\(max(1, limit))",
         "--format=%H%x00%P%x00%an%x00%at%x00%s"] + (all ? ["--all"] : ["HEAD"]) + ["--"]
    }

    private static func objectName(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.allSatisfy(\.isHexDigit)
    }

    public static func commits(_ raw: String) throws -> [Commit] {
        var fields = raw.components(separatedBy: "\0")
        if fields.last == "" { fields.removeLast() }
        guard fields.count.isMultiple(of: 5) else { throw Failure.invalidOutput }
        return try stride(from: 0, to: fields.count, by: 5).map { i in
            let parents = fields[i + 1].split(separator: " ").map(String.init)
            guard objectName(fields[i]), parents.allSatisfy(objectName),
                  let seconds = TimeInterval(fields[i + 3]) else { throw Failure.invalidOutput }
            return Commit(id: fields[i], parents: parents, author: fields[i + 2],
                          date: Date(timeIntervalSince1970: seconds), subject: fields[i + 4])
        }
    }

    public static func files(_ raw: String) throws -> [File] {
        var items = raw.split(separator: "\0").map(String.init).makeIterator()
        var files: [File] = []
        while let status = items.next() {
            let renamed = status.hasPrefix("R") || status.hasPrefix("C")
            let old = renamed ? items.next() : nil
            guard let path = items.next() else { throw Failure.invalidOutput }
            files.append(File(status: status, path: path, previous: old))
        }
        return files
    }

    public static func diffArguments(commit: Commit, base: String?, file: File?) throws -> [String] {
        guard objectName(commit.id) else { throw Failure.invalidOutput }
        var args = ["diff-tree", "-r", "--no-commit-id", "-M", "--no-ext-diff", "--no-textconv", "--no-color"]
        args += file == nil ? ["--name-status", "-z"] : ["-p", "--diff-algorithm=histogram", "--unified=3"]
        if let base {
            guard objectName(base) else { throw Failure.invalidOutput }
            args += [base, commit.id]
        } else {
            guard commit.parents.isEmpty else { throw Failure.invalidOutput }
            args += ["--root", commit.id]
        }
        args.append("--")
        if let file {
            if let old = file.previous { args.append(old) }
            args.append(file.path)
        }
        return args
    }
}

#if os(macOS)
extension GitChanges {
    public static func history(root: String, limit: Int, all: Bool, token: CommandCancellation) throws -> [GitHistory.Commit] {
        try GitHistory.commits(run(root, GitHistory.logArguments(limit: limit, all: all), cancellation: token))
    }

    public static func files(root: String, commit: GitHistory.Commit, base: String?,
                             token: CommandCancellation) throws -> [GitHistory.File] {
        try GitHistory.files(run(root, GitHistory.diffArguments(commit: commit, base: base, file: nil), cancellation: token))
    }

    public static func patch(root: String, commit: GitHistory.Commit, base: String?, file: GitHistory.File,
                             token: CommandCancellation) throws -> Preview {
        let args = try GitHistory.diffArguments(commit: commit, base: base, file: file)
        return try parsePatch(run(root, args, cancellation: token))
    }
}
#endif
