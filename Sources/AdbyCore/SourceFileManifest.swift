#if os(macOS)
import CoreServices
import Foundation
import Darwin

/// Caches paths only, never file contents. Git remains the authority for scope.
/// Filesystem notifications invalidate changed top-level subtrees; policy changes
/// and lost events rebuild the entire manifest. Explicit refresh always rebuilds.
public final class SourceFileManifest: @unchecked Sendable {
    private static let registryLock = NSLock()
    private static var registry: [String: SourceFileManifest] = [:]
    private static var order: [String] = []

    public static func shared(roots: [String]) -> SourceFileManifest {
        let normalized = Array(Set(roots.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0).standardizedFileURL.path })).sorted()
        let key = normalized.joined(separator: "\0")
        registryLock.lock(); defer { registryLock.unlock() }
        if let found = registry[key] { return found }
        let manifest = SourceFileManifest(roots: normalized)
        registry[key] = manifest; order.append(key)
        // One manifest per checkout: up to eight terminal tabs plus the primary
        // project, so a four-entry cache would thrash and rescan constantly.
        if order.count > 8 { registry.removeValue(forKey: order.removeFirst()) }
        return manifest
    }

    private let roots: [String]
    private let lock = NSLock()
    private var entries: [String: Set<String>] = [:]
    private var sorted: [String] = []
    private var watcher: SourceFileEvents?
    private var policy: [String: Stamp] = [:]
    private var valid = false
    // Accessed by tests only after synchronous requests finish.
    private(set) var fullScans = 0
    private(set) var subtreeScans = 0

    public init(roots: [String]) {
        self.roots = Array(Set(roots.filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0).standardizedFileURL.path })).sorted()
    }

    public func files(cancellation: CommandCancellation, forceRefresh: Bool = false) throws -> [String] {
        while !lock.try() {
            try ProjectSources.check(cancellation)
            Thread.sleep(forTimeInterval: 0.005)
        }
        defer { lock.unlock() }
        try ProjectSources.check(cancellation)
        let changes = watcher?.drain()
        let policyChanged = policy.contains { Stamp($0.key) != $0.value }
        if forceRefresh || !valid || watcher == nil || changes?.rescan == true || policyChanged {
            try rebuild(cancellation)
        } else if let changes, !changes.paths.isEmpty {
            // Clear validity before consuming events: a cancelled/failed refresh
            // must not leave a partially updated snapshot reusable by another job.
            valid = false
            var updated = entries
            for root in roots {
                let canonical = Self.canonical(root)
                let paths = changes.paths.filter { Self.within($0, canonical) }
                var subtrees = Set<String>()
                for path in paths {
                    if path == canonical || path.split(separator: "/").contains(".git") ||
                        URL(fileURLWithPath: path).lastPathComponent == ".gitignore" {
                        try rebuild(cancellation)
                        return sorted
                    }
                    let relative = String(path.dropFirst(canonical == "/" ? 1 : canonical.count + 1))
                    if let first = relative.split(separator: "/").first { subtrees.insert(String(first)) }
                }
                guard !subtrees.isEmpty else { continue }
                let refreshed = try ProjectSources.files(roots: [root], cancellation: cancellation,
                                                         subpaths: subtrees.sorted())
                updated[root] = (updated[root] ?? []).filter { path in
                    !subtrees.contains { Self.within(path, (root == "/" ? root : root + "/") + $0) }
                }.union(refreshed)
                subtreeScans += 1
            }
            try ProjectSources.check(cancellation)
            entries = updated
            sorted = Set(updated.values.flatMap { $0 }).sorted()
            valid = true
        }
        try ProjectSources.check(cancellation)
        return sorted
    }

    private func rebuild(_ cancellation: CommandCancellation) throws {
        valid = false
        // Replay events occurring during enumeration, including before the new
        // watch starts. A mid-scan edit is never silently acknowledged.
        let since = FSEventsGetCurrentEventId()
        var updated: [String: Set<String>] = [:]
        var discovered = Set<String>()
        for root in roots {
            updated[root] = Set(try ProjectSources.files(roots: [root], cancellation: cancellation,
                                                       discoveredRoot: { discovered.insert($0) }))
        }
        var dependencies = Set<String>()
        var gitDirectories = Set<String>()
        let environment = ProcessInfo.processInfo.environment
        let systemConfig = CommandRunner.run("/usr/bin/git", ["var", "GIT_CONFIG_SYSTEM"],
                                             environment: environment, timeout: 30, cancellation: cancellation)
        try ProjectSources.check(cancellation)
        let systemPath = String(decoding: systemConfig.1, as: UTF8.self).dropLast()
        let home = environment["HOME"] ?? NSHomeDirectory()
        let xdg = environment["XDG_CONFIG_HOME"] ?? home + "/.config"
        dependencies.formUnion([home + "/.gitconfig", xdg + "/git/config", xdg + "/git/ignore",
                                "/etc/gitconfig", "/usr/local/etc/gitconfig"])
        for root in discovered {
            try ProjectSources.check(cancellation)
            // A configured root can itself be a symlink. Watching its previous
            // target cannot detect retargeting, so also validate root identity.
            dependencies.insert(root)
            for path in [environment["GIT_CONFIG_GLOBAL"], environment["GIT_CONFIG_SYSTEM"],
                         systemConfig.0 == 0 && !systemPath.isEmpty ? String(systemPath) : nil].compactMap({ $0 }) {
                dependencies.insert(Self.resolve(path, relativeTo: URL(fileURLWithPath: root)).path)
            }
            // Parent ignore files matter when a configured root is a subtree.
            var ancestor = URL(fileURLWithPath: root)
            var ancestorIgnores = Set<String>()
            while true {
                let git = ancestor.appendingPathComponent(".git")
                dependencies.insert(git.path)
                ancestorIgnores.insert(ancestor.appendingPathComponent(".gitignore").path)
                var directory: ObjCBool = false
                if FileManager.default.fileExists(atPath: git.path, isDirectory: &directory) {
                    var metadata = git
                    if !directory.boolValue, let text = try? String(contentsOf: git, encoding: .utf8),
                       text.hasPrefix("gitdir: ") {
                        metadata = Self.resolve(String(text.dropFirst(8)).trimmingCharacters(in: .newlines),
                                                relativeTo: ancestor)
                    }
                    gitDirectories.insert(Self.canonical(metadata.path))
                    dependencies.insert(metadata.appendingPathComponent("commondir").path)
                    if let common = try? String(contentsOf: metadata.appendingPathComponent("commondir"), encoding: .utf8) {
                        gitDirectories.insert(Self.canonical(Self.resolve(common.trimmingCharacters(in: .newlines),
                                                                          relativeTo: metadata).path))
                    }
                    dependencies.formUnion(ancestorIgnores)
                    break
                }
                let parent = ancestor.deletingLastPathComponent()
                if parent == ancestor { break }
                ancestor = parent
            }
            dependencies.insert(root + "/.gitignore")
            // NUL-delimited origins support special paths. Values are used only
            // to discover ignore/config dependencies, never logged or retained.
            let config = CommandRunner.run("/usr/bin/git", ["-C", root, "config", "--null", "--show-origin", "--list"],
                                           environment: environment, timeout: 30, cancellation: cancellation)
            try ProjectSources.check(cancellation)
            guard config.0 == 0 else { throw ProjectSources.Failure(L("Unable to read Git ignore rules.")) }
            let records = config.1.split(separator: 0, omittingEmptySubsequences: false)
            for index in stride(from: 0, to: max(0, records.count - 1), by: 2) {
                let origin = String(decoding: records[index], as: UTF8.self)
                let entry = String(decoding: records[index + 1], as: UTF8.self).split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                var base = URL(fileURLWithPath: root)
                if origin.hasPrefix("file:") {
                    let file = Self.resolve(String(origin.dropFirst(5)), relativeTo: base)
                    dependencies.insert(file.path)
                    base = file.deletingLastPathComponent()
                }
                guard entry.count == 2 else { continue }
                let key = entry[0].lowercased()
                var value = String(entry[1])
                let isPolicyPath = key == "core.excludesfile" || key == "include.path" ||
                    (key.hasPrefix("includeif.") && key.hasSuffix(".path"))
                if isPolicyPath && value.hasPrefix("%(") {
                    // Git expands installation-prefix paths itself; Foundation
                    // only knows tilde expansion.
                    let expanded = CommandRunner.run("/usr/bin/git",
                        ["-C", root, "config", "--null", "--path", "--get", String(entry[0])],
                        environment: environment, timeout: 30, cancellation: cancellation)
                    try ProjectSources.check(cancellation)
                    guard expanded.0 == 0, let path = expanded.1.split(separator: 0).first else {
                        throw ProjectSources.Failure(L("Unable to read Git ignore rules."))
                    }
                    value = String(decoding: path, as: UTF8.self)
                }
                if key == "core.excludesfile" {
                    dependencies.insert(Self.resolve(value, relativeTo: URL(fileURLWithPath: root)).path)
                } else if key == "include.path" || (key.hasPrefix("includeif.") && key.hasSuffix(".path")) {
                    dependencies.insert(Self.resolve(value, relativeTo: base).path)
                }
            }
        }
        for directory in gitDirectories {
            dependencies.formUnion(["config", "config.worktree", "index", "HEAD", "info/exclude", "commondir"].map { directory + "/" + $0 })
        }
        // Include even ignored .gitignore files: they still define Git policy.
        // Events cover nested ignore files; known ones also get immediate stat validation.
        for path in updated.values.flatMap({ $0 }) where URL(fileURLWithPath: path).lastPathComponent == ".gitignore" {
            dependencies.insert(path)
        }
        // Older Git versions cannot identify their compiled-in system config.
        // Keep full-refresh behavior rather than cache an incomplete dependency set.
        let nextWatcher = Self.canWatch(systemConfigStatus: systemConfig.0, environment: environment) ?
            SourceFileEvents(roots: roots.map(Self.canonical), policy: dependencies.map(Self.canonical),
                             repositories: Array(gitDirectories), since: since) : nil
        try ProjectSources.check(cancellation)
        watcher = nextWatcher
        policy = Dictionary(uniqueKeysWithValues: dependencies.map { ($0, Stamp($0)) })
        entries = updated
        sorted = Set(updated.values.flatMap { $0 }).sorted()
        fullScans += 1
        valid = true
    }

    private static func resolve(_ path: String, relativeTo base: URL) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        return (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded)).standardizedFileURL
    }
    fileprivate static func canonical(_ path: String) -> String {
        // Foundation deliberately abbreviates /private/var and /private/tmp;
        // FSEvents does not. Resolve existing ancestors with POSIX realpath.
        var candidate = URL(fileURLWithPath: path).standardizedFileURL
        var suffix: [String] = []
        while true {
            if let resolved = realpath(candidate.path, nil) {
                defer { free(resolved) }
                let base = String(cString: resolved)
                return suffix.reversed().reduce(base) { ($0 == "/" ? $0 : $0 + "/") + $1 }
            }
            let parent = candidate.deletingLastPathComponent()
            if parent == candidate { return path }
            suffix.append(candidate.lastPathComponent)
            candidate = parent
        }
    }
    fileprivate static func within(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? root : root + "/")
    }
    static func requiresFullScan(_ flags: FSEventStreamEventFlags) -> Bool {
        flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
                       kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged |
                       kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagMount |
                       kFSEventStreamEventFlagUnmount) != 0
    }
    static func canWatch(systemConfigStatus: Int32, environment: [String: String]) -> Bool {
        // These overrides can move Git metadata away from the root's .git
        // entry. Preserve Git's behavior with full scans rather than guess.
        systemConfigStatus == 0 && ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_CONFIG"]
            .allSatisfy { environment[$0] == nil }
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanos: Int
        let changeSeconds: Int
        let changeNanos: Int
        init(_ path: String) {
            var value = stat()
            if stat(path, &value) != 0 { value = stat() }
            device = value.st_dev; inode = UInt64(value.st_ino); size = value.st_size
            seconds = value.st_mtimespec.tv_sec; nanos = value.st_mtimespec.tv_nsec
            changeSeconds = value.st_ctimespec.tv_sec; changeNanos = value.st_ctimespec.tv_nsec
        }
    }
}

/// The C callback owns only a journal, not the manifest or a window.
private final class SourceFileEvents {
    struct Changes { var paths = Set<String>(); var rescan = false }
    private final class Journal {
        let lock = NSLock()
        let roots: [String], policy: [String], repositories: [String]
        var changes = Changes()
        init(roots: [String], policy: [String], repositories: [String]) {
            self.roots = roots; self.policy = policy; self.repositories = repositories
        }
        func record(_ paths: [String], _ flags: UnsafePointer<FSEventStreamEventFlags>) {
            lock.lock(); defer { lock.unlock() }
            for (index, path) in paths.enumerated() {
                let flag = flags[index]
                if flag & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
                if SourceFileManifest.requiresFullScan(flag) { changes.rescan = true }
                let moved = flag & UInt32(kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0
                if policy.contains(where: { $0 == path || (moved && SourceFileManifest.within($0, path)) }) ||
                    repositories.contains(where: { SourceFileManifest.within(path, $0) }) {
                    changes.rescan = true
                } else if roots.contains(where: { SourceFileManifest.within(path, $0) }) {
                    let name = URL(fileURLWithPath: path).lastPathComponent
                    if name == ".gitignore" || name == ".git" { changes.rescan = true }
                    else if flag & UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved |
                                           kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemInodeMetaMod) != 0 {
                        changes.paths.insert(path)
                    }
                }
                if changes.paths.count > 512 { changes.paths.removeAll(); changes.rescan = true }
            }
        }
    }
    private let journal: Journal
    private let queue = DispatchQueue(label: "adby.source-file-events", qos: .utility)
    private var stream: FSEventStreamRef?
    private var started = false

    init?(roots: [String], policy: [String], repositories: [String], since: FSEventStreamEventId) {
        guard !roots.isEmpty else { return nil }
        journal = Journal(roots: roots, policy: policy, repositories: repositories)
        let contextPointer = Unmanaged.passUnretained(journal).toOpaque()
        var context = FSEventStreamContext(version: 0, info: contextPointer, retain: nil, release: nil, copyDescription: nil)
        // External policies are stat-validated on every request. Do not watch
        // their parent directories (potentially the user's entire home or "/").
        let watched = Set(roots + repositories)
        guard let created = FSEventStreamCreate(nil, { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let paths = unsafeBitCast(rawPaths, to: NSArray.self) as! [String]
            Unmanaged<Journal>.fromOpaque(info).takeUnretainedValue().record(Array(paths.prefix(count)), flags)
        }, &context, Array(watched) as CFArray, since, 0.05,
        UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)) else {
            return nil
        }
        stream = created
        FSEventStreamSetDispatchQueue(created, queue)
        started = FSEventStreamStart(created)
        if !started { return nil }
    }
    deinit {
        guard let stream else { return }
        if started { FSEventStreamStop(stream) }
        FSEventStreamInvalidate(stream)
        queue.sync {}
        FSEventStreamRelease(stream)
    }
    func drain() -> Changes {
        guard let stream else { return Changes(rescan: true) }
        FSEventStreamFlushSync(stream)
        journal.lock.lock(); defer { journal.lock.unlock() }
        let changes = journal.changes
        journal.changes = Changes()
        return changes
    }
}
#endif
