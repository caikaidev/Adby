#if os(macOS)
import Foundation

/// One linked checkout reported by `git worktree list`. The main checkout is
/// included so callers can treat it as a special worktree instead of a separate
/// concept.
public struct GitWorktree: Identifiable, Equatable, Sendable {
    public let path: String
    public let head: String?
    public let branch: String?
    public let isMain: Bool
    public let isBare: Bool
    public let isDetached: Bool
    public let isLocked: Bool
    public let lockReason: String?
    public let isPrunable: Bool

    public init(path: String, head: String? = nil, branch: String? = nil, isMain: Bool = false,
                isBare: Bool = false, isDetached: Bool = false, isLocked: Bool = false,
                lockReason: String? = nil, isPrunable: Bool = false) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isMain = isMain
        self.isBare = isBare
        self.isDetached = isDetached
        self.isLocked = isLocked
        self.lockReason = lockReason
        self.isPrunable = isPrunable
    }

    public var id: String { path }
    public var shortHead: String? { head.map { String($0.prefix(7)) } }
    public var displayName: String {
        if let branch, !branch.isEmpty { return branch }
        if let shortHead { return "detached@\(shortHead)" }
        return URL(fileURLWithPath: path).lastPathComponent
    }
}

public struct GitWorktreeStatus: Equatable, Sendable {
    public let changedCount: Int
    public var isClean: Bool { changedCount == 0 }
    public init(changedCount: Int) { self.changedCount = changedCount }
}

/// One branch that a new worktree can check out or start from. A local branch
/// already checked out in a worktree cannot be checked out again, so the
/// worktree path travels with it and the UI can explain why it is unavailable.
/// Remote-tracking branches are listed so a new branch can start from them.
public struct GitBranch: Identifiable, Equatable, Sendable {
    public let name: String
    public let shortHash: String
    public let upstream: String?
    public let worktreePath: String?
    public let isRemote: Bool
    /// Title of the branch's latest commit, shown as context in the switcher.
    public let subject: String?

    public init(name: String, shortHash: String, upstream: String? = nil,
                worktreePath: String? = nil, isRemote: Bool = false, subject: String? = nil) {
        self.name = name
        self.shortHash = shortHash
        self.upstream = upstream
        self.worktreePath = worktreePath
        self.isRemote = isRemote
        self.subject = subject
    }

    public var id: String { name }
    public var isCheckedOut: Bool { worktreePath != nil }
    public var canCheckOut: Bool { !isRemote && worktreePath == nil }
}

/// Read/write Git worktree operations. Every command is bounded, uses an
/// argument array and never relies on a shell, so paths with spaces or CJK are
/// safe. Destructive operations stay explicit: nothing here uses `--force` and
/// no branch is ever deleted.
public enum GitWorktrees {
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
        public init(message: String) { self.message = message }
    }

    public static var managedRoot: String {
        if let override = ProcessInfo.processInfo.environment["ADBY_WORKTREES_ROOT"],
           let canonical = canonical(override) {
            return canonical
        }
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("AdbyWorktrees", isDirectory: true).path
    }

    public static func list(repository: String) throws -> [GitWorktree] {
        guard let root = canonical(repository) else {
            throw Failure(message: L("Choose a Git repository first."))
        }
        let response = run(root, ["worktree", "list", "--porcelain"])
        guard response.0 == 0 else { throw Failure(message: safeOutput(response.1)) }
        return parsePorcelain(response.1, repository: root)
    }

    /// Fetch and prune remote refs. Bounded and non-interactive, so a caller
    /// can refresh remote branches before proposing a base for a new branch.
    /// A repository without a configured remote is a silent no-op.
    public static func fetch(repository: String) throws {
        guard let root = canonical(repository) else {
            throw Failure(message: L("Choose a Git repository first."))
        }
        let response = run(root, ["fetch", "--prune", "--quiet"], timeout: 180)
        guard response.0 == 0 else { throw Failure(message: safeOutput(response.1)) }
    }

    /// Local branches first, then remote-tracking branches, each most recently
    /// committed first. Local branches carry the worktree that owns them so
    /// callers can offer them as a base but not as a second checkout.
    /// The newest remote release branch, the usual base for a new worktree.
    /// A candidate is a remote branch whose name mentions "release" and carries
    /// a dotted version, like `origin/release/2.95.0` or `origin/release_2_95`.
    /// The highest version wins; on the same version a name that ends with
    /// `release/<version>` beats a looser mention, and the freshest commit
    /// (the input order, most recent first) breaks the remaining tie. Nil when
    /// no remote branch looks like a release.
    public static func latestReleaseBranch(in branches: [GitBranch]) -> GitBranch? {
        var best: (branch: GitBranch, version: [Int], strict: Bool, index: Int)?
        for (index, branch) in branches.enumerated() {
            guard branch.isRemote, !branch.name.hasSuffix("/HEAD"),
                  branch.name.lowercased().contains("release"),
                  let version = releaseVersion(in: branch.name) else { continue }
            let strict = isStrictReleaseName(branch.name)
            guard let current = best else {
                best = (branch, version, strict, index)
                continue
            }
            let wins: Bool
            if newerVersion(version, than: current.version) {
                wins = true
            } else if newerVersion(current.version, than: version) {
                wins = false
            } else if strict != current.strict {
                wins = strict
            } else {
                wins = index < current.index
            }
            if wins { best = (branch, version, strict, index) }
        }
        return best?.branch
    }

    /// Element-wise numeric comparison; a shorter tail pads with zeros, so
    /// `2.95` counts as the same version as `2.95.0`.
    static func newerVersion(_ a: [Int], than b: [Int]) -> Bool {
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    /// The first dotted numeric run in a name: `2.95.0`, `2_95_1` and
    /// `2.95.0_test` all yield their leading numeric part.
    static func releaseVersion(in name: String) -> [Int]? {
        guard let start = name.firstIndex(where: \.isNumber) else { return nil }
        var version: [Int] = []
        var index = start
        var expectingDigits = true
        while index < name.endIndex {
            if expectingDigits {
                guard name[index].isNumber else { break }
                var digits = ""
                while index < name.endIndex, name[index].isNumber {
                    digits.append(name[index])
                    index = name.index(after: index)
                }
                version.append(Int(digits) ?? 0)
            } else {
                guard name[index] == "." || name[index] == "_" else { break }
                index = name.index(after: index)
                guard index < name.endIndex, name[index].isNumber else { break }
            }
            expectingDigits.toggle()
        }
        return version.isEmpty ? nil : version
    }

    /// True when the name ends with a `release` token directly followed by its
    /// version, like `origin/release/2.95.0` or `release_2_95`, instead of only
    /// mentioning a release somewhere inside a longer name.
    static func isStrictReleaseName(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard let range = lower.range(of: "release", options: .backwards) else { return false }
        var tail = lower[range.upperBound...].drop { "/_.-".contains($0) }
        if tail.first == "v" { tail = tail.dropFirst() }
        guard let first = tail.first, first.isNumber else { return false }
        var index = tail.startIndex
        var expectingDigits = true
        while index < tail.endIndex {
            if expectingDigits {
                guard tail[index].isNumber else { return false }
                while index < tail.endIndex, tail[index].isNumber {
                    index = tail.index(after: index)
                }
            } else {
                guard tail[index] == "." || tail[index] == "_" else { return false }
                index = tail.index(after: index)
                guard index < tail.endIndex, tail[index].isNumber else { return false }
            }
            expectingDigits.toggle()
        }
        return true
    }

    /// Local branches first, then remote-tracking branches, each most recently
    /// committed first. Local branches carry the worktree that owns them so
    /// callers can offer them as a base but not as a second checkout.
    public static func branches(repository: String) throws -> [GitBranch] {
        guard let root = canonical(repository) else {
            throw Failure(message: L("Choose a Git repository first."))
        }
        guard let worktrees = try? list(repository: root) else {
            throw Failure(message: L("Could not read the branches of this repository."))
        }
        var owners: [String: String] = [:]
        for worktree in worktrees {
            guard let branch = worktree.branch, !branch.isEmpty else { continue }
            owners[branch] = owners[branch] ?? worktree.path
        }
        let format = "%(refname:short)%00%(objectname:short)%00%(upstream:short)%00%(committerdate:unix)%00%(subject)"
        let locals = run(root, ["for-each-ref", "--sort=-committerdate",
                                "--format=" + format, "refs/heads"], timeout: 20)
        guard locals.0 == 0 else { throw Failure(message: safeOutput(locals.1)) }
        var result = parseBranches(locals.1, owners: owners, isRemote: false)
        var seen = Set(result.map(\.name))
        let remotes = run(root, ["for-each-ref", "--sort=-committerdate",
                                 "--format=" + format, "refs/remotes"], timeout: 20)
        if remotes.0 == 0 {
            for item in parseBranches(remotes.1, owners: [:], isRemote: true)
            where !seen.contains(item.name) && !item.name.hasSuffix("/HEAD") {
                seen.insert(item.name)
                result.append(item)
            }
        }
        return result
    }

    static func parseBranches(_ text: String, owners: [String: String], isRemote: Bool) -> [GitBranch] {
        var result: [GitBranch] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard let name = fields.first, !name.isEmpty else { continue }
            let hash = fields.count > 1 ? fields[1] : ""
            let upstream = fields.count > 2 && !fields[2].isEmpty ? fields[2] : nil
            let subject = fields.count > 4 && !fields[4].isEmpty ? fields[4] : nil
            result.append(GitBranch(name: name, shortHash: hash, upstream: upstream,
                                    worktreePath: owners[name], isRemote: isRemote,
                                    subject: subject))
        }
        return result
    }

    /// Title of a revision's latest commit. Used for detached-HEAD checkouts
    /// whose branch list has no entry; nil when the revision cannot be read.
    public static func commitSubject(repository: String, revision: String) -> String? {
        guard let root = canonical(repository), !revision.isEmpty,
              !revision.contains("\0") else { return nil }
        let response = run(root, ["log", "-1", "--format=%s", revision], timeout: 10)
        guard response.0 == 0 else { return nil }
        let subject = response.1.trimmingCharacters(in: .whitespacesAndNewlines)
        return subject.isEmpty ? nil : subject
    }

    /// Git top-level for a selected folder, or nil when the folder is not
    /// inside a non-bare working tree. A module subdirectory resolves to the
    /// repository root.
    public static func repositoryRoot(for path: String) -> String? {
        guard let directory = canonical(path) else { return nil }
        var isDirectoryValue: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectoryValue),
              isDirectoryValue.boolValue else { return nil }
        let response = run(directory, ["rev-parse", "--show-toplevel"], timeout: 10)
        guard response.0 == 0 else { return nil }
        return canonical(response.1.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Explicit user action from the project chooser. Never called implicitly.
    public static func initialize(at path: String) throws -> String {
        guard let directory = canonical(path) else {
            throw Failure(message: L("Choose a folder to initialize."))
        }
        var isDirectoryValue: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectoryValue),
              isDirectoryValue.boolValue else {
            throw Failure(message: L("Choose an existing folder."))
        }
        if let root = repositoryRoot(for: directory) { return root }
        let response = run(directory, ["init", "-q"], timeout: 60)
        guard response.0 == 0 else { throw Failure(message: safeOutput(response.1)) }
        guard let root = repositoryRoot(for: directory) else {
            throw Failure(message: L("Git initialized the folder, but its repository root could not be read."))
        }
        return root
    }

    /// Absolute, symlink-resolved path used for comparisons and display.
    public static func canonical(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
        return url.path == "/" ? nil : url.path
    }

    public static func isInside(_ root: String, _ path: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    /// Directory Git will create. The repository name is stable on disk; a short
    /// lexical hash keeps two same-named repositories apart.
    public static func proposedPath(repository: String, branch: String) -> String {
        let repo = canonical(repository) ?? repository
        let name = URL(fileURLWithPath: repo).lastPathComponent
        let suffix = stableHash(repo)
        let slug = branchSlug(branch)
        return URL(fileURLWithPath: managedRoot)
            .appendingPathComponent("\(name)-\(suffix)", isDirectory: true)
            .appendingPathComponent(slug, isDirectory: true).path
    }

    @discardableResult
    public static func add(repository: String, path: String, branch: String,
                            base: String, createBranch: Bool) throws -> GitWorktree {
        guard let root = canonical(repository) else {
            throw Failure(message: L("Choose a Git repository first."))
        }
        guard let destination = canonicalParent(path) else {
            throw Failure(message: L("Choose an absolute worktree location."))
        }
        guard !FileManager.default.fileExists(atPath: destination) else {
            throw Failure(message: L("A folder already exists at %@.", destination))
        }
        let trimmedBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBranch.isEmpty else {
            throw Failure(message: L("Enter a branch name."))
        }
        guard trimmedBranch.count <= 255, !trimmedBranch.contains("\0") else {
            throw Failure(message: L("The branch name is not valid."))
        }
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty, !trimmedBase.contains("\0") else {
            throw Failure(message: L("Choose a base revision."))
        }

        let worktrees = try list(repository: root)
        if let existing = worktrees.first(where: { canonical($0.path) == destination }) {
            throw Failure(message: L("%@ is already a worktree of this repository.", existing.displayName))
        }
        for worktree in worktrees {
            guard let path = canonical(worktree.path) else { continue }
            guard !isInside(path, destination) else {
                throw Failure(message: L("The worktree location overlaps the checkout at %@.", worktree.displayName))
            }
        }
        if createBranch {
            let check = runStrict(root, ["check-ref-format", "--branch", trimmedBranch])
            guard check.0 == 0 else {
                throw Failure(message: L("The branch name is not valid."))
            }
            let existing = run(root, ["show-ref", "--verify", "--quiet", "refs/heads/" + trimmedBranch])
            guard existing.0 != 0 else {
                throw Failure(message: L("Branch %@ already exists. Pick another name or check out the existing branch.",
                                         trimmedBranch))
            }
        } else {
            let existing = run(root, ["show-ref", "--verify", "--quiet", "refs/heads/" + trimmedBranch])
            guard existing.0 == 0 else {
                throw Failure(message: L("Branch %@ does not exist.", trimmedBranch))
            }
            if let owner = worktrees.first(where: { $0.branch == trimmedBranch }) {
                let folder = URL(fileURLWithPath: owner.path).lastPathComponent
                throw Failure(message: L("Branch %@ is already checked out at %@. Pick another branch or create a new one.",
                                          trimmedBranch, folder))
            }
        }
        let baseCheck = run(root, ["rev-parse", "--verify", "--quiet", trimmedBase + "^{commit}"])
        guard baseCheck.0 == 0 else {
            throw Failure(message: L("The base revision could not be found."))
        }

        do {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: destination).deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw Failure(message: L("Could not create the worktree folder: %@", error.localizedDescription))
        }

        var arguments = ["worktree", "add"]
        if createBranch { arguments += ["-b", trimmedBranch] }
        arguments += [destination]
        arguments.append(createBranch ? trimmedBase : trimmedBranch)
        let response = run(root, arguments, timeout: 120)
        guard response.0 == 0 else {
            throw Failure(message: safeOutput(response.1))
        }
        guard let created = try list(repository: root).first(where: { canonical($0.path) == destination }) else {
            throw Failure(message: L("Git created the worktree, but it was not reported afterwards. Refresh Worktrees."))
        }
        return created
    }

    /// Only app-managed, clean, unlocked worktrees can be removed. The branch is
    /// intentionally kept; deleting a branch is a separate, explicit action.
    public static func remove(repository: String, path: String) throws {
        guard let root = canonical(repository), let target = canonical(path) else {
            throw Failure(message: L("Choose a Git repository first."))
        }
        guard isInside(managedRoot, target) else {
            throw Failure(message: L("Only worktrees created under Adby’s Worktrees folder can be removed here."))
        }
        guard let worktree = try list(repository: root).first(where: { canonical($0.path) == target }) else {
            throw Failure(message: L("This folder is not a worktree of the current repository."))
        }
        guard !worktree.isMain else {
            throw Failure(message: L("The main checkout cannot be removed."))
        }
        guard !worktree.isLocked else {
            throw Failure(message: L("This worktree is locked%@.", worktree.lockReason.map { ": " + $0 } ?? ""))
        }
        guard !worktree.isPrunable else {
            throw Failure(message: L("This worktree record is stale. Use Prune Worktrees instead."))
        }
        let status = try status(path: target)
        guard status.isClean else {
            throw Failure(message: L("This worktree has %@ local change(s). Commit or discard them before removing it.",
                                     status.changedCount))
        }
        let response = run(root, ["worktree", "remove", target], timeout: 120)
        guard response.0 == 0 else {
            throw Failure(message: safeOutput(response.1))
        }
    }

    public static func prune(repository: String) throws {
        guard let root = canonical(repository) else {
            throw Failure(message: L("Choose a Git repository first."))
        }
        let response = run(root, ["worktree", "prune"], timeout: 60)
        guard response.0 == 0 else { throw Failure(message: safeOutput(response.1)) }
    }

    public static func status(path: String) throws -> GitWorktreeStatus {
        guard let root = canonical(path) else {
            throw Failure(message: L("Choose a worktree first."))
        }
        let response = run(root, ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames",
                                  "--ignore-submodules=none"], timeout: 20)
        guard response.0 == 0 else {
            throw Failure(message: L("Could not read the worktree status. Refresh and try again."))
        }
        let records = response.1.split(separator: "\0")
        return GitWorktreeStatus(changedCount: records.count)
    }

    /// Top-level ignored files that a fresh worktree usually needs: local SDK
    /// paths and project configuration. Directories are never listed.
    public static func localCopyCandidates(repository: String, limit: Int = 50) -> [String] {
        guard let root = canonical(repository) else { return [] }
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsSubdirectoryDescendants])
        } catch { return [] }
        var candidates: [String] = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard candidates.count < limit else { break }
            let name = file.lastPathComponent
            guard name != ".git", !name.hasPrefix(".") || name == ".adby.json" else { continue }
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576 else { continue }
            let ignored = run(root, ["check-ignore", "-q", "--", name], timeout: 5)
            guard ignored.0 == 0 else { continue }
            candidates.append(name)
        }
        return candidates
    }

    public static func copyLocalFiles(repository: String, to path: String, names: [String]) throws {
        guard let root = canonical(repository), let destination = canonical(path) else {
            throw Failure(message: L("Choose a Git repository first."))
        }
        let sourceRoot = URL(fileURLWithPath: root)
        let destinationRoot = URL(fileURLWithPath: destination)
        for name in Set(names).sorted() {
            guard !name.isEmpty, !name.contains("/"), !name.contains("\0"),
                  name != ".", name != "..", name.lowercased() != ".git" else { continue }
            let source = sourceRoot.appendingPathComponent(name)
            let target = destinationRoot.appendingPathComponent(name)
            guard (try? source.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  !FileManager.default.fileExists(atPath: target.path) else { continue }
            do {
                try FileManager.default.copyItem(at: source, to: target)
            } catch {
                throw Failure(message: L("Could not copy %@: %@", name, error.localizedDescription))
            }
        }
    }

    public static func safeOutput(_ output: String) -> String {
        GitActions.safeOutput(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Parsing

    static func parsePorcelain(_ text: String, repository: String) -> [GitWorktree] {
        var result: [GitWorktree] = []
        var path: String?
        var head: String?
        var branch: String?
        var bare = false
        var detached = false
        var locked = false
        var lockReason: String?
        var prunable = false

        func reset() {
            path = nil; head = nil; branch = nil
            bare = false; detached = false; locked = false; lockReason = nil; prunable = false
        }
        func flush() {
            guard let path else { return }
            result.append(GitWorktree(path: path, head: head, branch: branch,
                                      isMain: result.isEmpty, isBare: bare, isDetached: detached,
                                      isLocked: locked, lockReason: lockReason, isPrunable: prunable))
            reset()
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("worktree ") {
                flush()
                path = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("HEAD ") {
                head = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            } else if line == "bare" {
                bare = true
            } else if line == "detached" {
                detached = true
            } else if line == "locked" {
                locked = true
            } else if line.hasPrefix("locked ") {
                locked = true
                lockReason = String(line.dropFirst("locked ".count))
            } else if line == "prunable" {
                prunable = true
            } else if line.hasPrefix("prunable ") {
                prunable = true
            }
        }
        flush()
        // `git worktree list` may report the repository itself with a path that
        // has a trailing slash on some filesystems; compare canonically.
        return result
    }

    // MARK: Process

    private static func run(_ repository: String, _ arguments: [String],
                             timeout: TimeInterval = 30) -> (Int32, String) {
        var environment = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
                    "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_PREFIX"] {
            environment.removeValue(forKey: key)
        }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_EDITOR"] = "/usr/bin/false"
        environment["LC_ALL"] = "C"
        let result = CommandRunner.run("/usr/bin/git",
            ["--no-pager", "-C", repository] + arguments,
            environment: environment, timeout: timeout, maxOutputBytes: 4 * 1_048_576)
        return (result.0, String(decoding: result.1, as: UTF8.self))
    }

    private static func runStrict(_ repository: String, _ arguments: [String]) -> (Int32, String) {
        run(repository, arguments, timeout: 10)
    }

    /// The parent must exist or be creatable; the leaf itself must not exist.
    private static func canonicalParent(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        guard url.path != "/" else { return nil }
        return url.resolvingSymlinksInPath().path
    }

    private static func branchSlug(_ branch: String) -> String {
        var slug = ""
        for character in branch.lowercased() {
            if character.isLetter || character.isNumber || character == "-" || character == "_" {
                slug.append(character)
            } else if !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        if slug.isEmpty { slug = "worktree" }
        return String(slug.prefix(64))
    }

    private static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(String(hash, radix: 16).suffix(8))
    }
}
#endif
