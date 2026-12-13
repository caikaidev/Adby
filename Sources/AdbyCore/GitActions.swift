#if os(macOS)
import Foundation

/// Runs one Git write command. The interactive implementation owns the PTY so
/// hooks can ask the user a question; the default remains bounded capture.
public typealias GitCommandExecution = @Sendable (
    _ repository: String, _ arguments: [String], _ timeout: TimeInterval
) -> (Int32, String)

/// Explicit user actions, separate from the cancellable read-only diff pipeline.
public enum GitActions {
    public enum FileAction: Sendable {
        case add, unstage, rollback
    }

    /// Whole-file operations. New files are never deleted by rollback.
    public static func perform(_ action: FileAction, entry: GitChanges.Entry) -> Result {
        let path = entry.path
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                  $0.isEmpty || $0 == "." || $0 == ".." || $0.lowercased() == ".git"
              }) else { return Result(succeeded: false, output: L("Invalid file path.")) }
        do {
            let snapshot = try GitChanges.scan(roots: [entry.repository], cancellation: CommandCancellation())
            guard snapshot.entries.contains(entry), entry.area != .conflict else {
                return Result(succeeded: false, output: L("Selected files changed or disappeared. Refresh and select again."))
            }
            // Even literal pathspecs recurse. Reject directories, submodules,
            // file/directory replacements and symlinked parent components.
            var url = URL(fileURLWithPath: entry.repository)
            for component in path.split(separator: "/").dropLast() {
                url.appendPathComponent(String(component))
                let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
                guard type == .typeDirectory else {
                    return Result(succeeded: false, output: L("Use the terminal for directories, submodules or file/directory replacements."))
                }
            }
            let type = try? FileManager.default.attributesOfItem(atPath: entry.absolutePath)[.type] as? FileAttributeType
            let index = try read(entry.repository, ["ls-files", "--stage", "-z", "--", path])
            guard type != .typeDirectory, !index.hasPrefix("160000 "),
                  !snapshot.entries.contains(where: {
                      $0.path != path && ($0.path.hasPrefix(path + "/") || path.hasPrefix($0.path + "/"))
                  }) else {
                return Result(succeeded: false, output: L("Use the terminal for directories, submodules or file/directory replacements."))
            }
            let arguments: [String]
            if action == .add {
                arguments = ["add", "--all", "--", path]
            } else {
                guard action == .rollback || entry.area == .staged,
                      entry.area != .untracked else {
                    return Result(succeeded: false, output: L("Refresh and select a staged or tracked file."))
                }
                let head = run(entry.repository, ["rev-parse", "--verify", "--quiet", "HEAD"])
                if head.0 != 0 {
                    // Distinguish an unborn branch from other read failures.
                    let branch = try read(entry.repository, ["symbolic-ref", "HEAD"])
                    let ref = run(entry.repository, ["show-ref", "--verify", "--quiet", branch])
                    guard ref.0 == 1 else { return result(head.0, head.1) }
                    arguments = ["rm", "--cached", "--force", "--", path]
                } else {
                    let tree = try read(entry.repository, ["ls-tree", "-z", "HEAD", "--", path])
                    guard !tree.hasPrefix("040000 "), !tree.hasPrefix("160000 ") else {
                        return Result(succeeded: false, output: L("Use the terminal for directories, submodules or file/directory replacements."))
                    }
                    if action == .rollback && !tree.isEmpty {
                        arguments = ["restore", "--source=HEAD", "--staged", "--worktree", "--", path]
                    } else if tree.isEmpty {
                        arguments = ["rm", "--cached", "--force", "--", path]
                    } else {
                        arguments = ["restore", "--source=HEAD", "--staged", "--", path]
                    }
                }
            }
            let response = run(entry.repository, arguments)
            return result(response.0, response.1)
        } catch {
            return Result(succeeded: false, output: safeOutput(error.localizedDescription))
        }
    }

    public struct Result: Sendable {
        public let succeeded: Bool
        public let output: String
        public init(succeeded: Bool, output: String) {
            self.succeeded = succeeded; self.output = output
        }
    }
    public struct PushTarget: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let repository: String
        public let branch: String
        public let remote: String
        public let remoteRef: String
        public let head: String
        public let setsUpstream: Bool
        // Keep URLs out of UI/logs: credential-bearing URLs are valid Git config.
        let pushURL: String
    }
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Interactive hooks may run a review agent. Only they get the longer
    /// deadline; captured Git writes keep the existing two-minute limit.
    private static func writeTimeout(_ execution: GitCommandExecution?) -> TimeInterval {
        execution == nil ? 120 : 30 * 60
    }

    private static func runCommand(_ repository: String, _ arguments: [String], timeout: TimeInterval,
                                   using execution: GitCommandExecution?) -> (Int32, String) {
        if let execution { return execution(repository, arguments, timeout) }
        return run(repository, arguments, timeout: timeout)
    }

    private static func run(_ repository: String, _ arguments: [String], timeout: TimeInterval = 120) -> (Int32, String) {
        var environment = ProcessInfo.processInfo.environment
        // Do not inherit a terminal's alternate repository/index. Preserve the
        // configured identity, credential helpers, SSH agent and signing setup.
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
                    "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_PREFIX"] {
            environment.removeValue(forKey: key)
        }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_EDITOR"] = "/usr/bin/false"
        environment["LC_ALL"] = "C"
        let (code, output) = CommandRunner.run("/usr/bin/git",
            ["--no-pager", "--literal-pathspecs", "-C", repository] + arguments,
            environment: environment, timeout: timeout, maxOutputBytes: 1_048_576)
        return (code, String(decoding: output, as: UTF8.self))
    }
    private static func read(_ repository: String, _ arguments: [String]) throws -> String {
        let (code, output) = run(repository, arguments, timeout: 10)
        guard code == 0 else { throw Failure(message: safeOutput(output)) }
        return output.hasSuffix("\n") ? String(output.dropLast()) : output
    }
    private static func result(_ code: Int32, _ output: String) -> Result {
        let uncertain = [CommandRunner.timedOut, CommandRunner.outputLimitExceeded, CommandRunner.cancelled].contains(code)
        let message = uncertain ? L("Git did not finish reporting. Inspect the repository and remote before retrying; the operation may have completed.") + "\n" : ""
        return Result(succeeded: code == 0, output: message + safeOutput(output))
    }
    public static func safeOutput(_ output: String) -> String {
        // Hook output stays local and is never sent to DiagnosticLog. Strip URL
        // tokens as Git/credential helpers may print authenticated remote URLs.
        output.replacingOccurrences(of: #"(?i)\b(?:https?|ssh)://[^\s]+"#,
                                    with: "<remote URL>", options: .regularExpression)
    }

    private static func validMessage(_ message: String) -> Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !message.contains("\0") && message.utf8.count <= 65_536
    }

    public static func commit(repository: String, message: String,
                              execute: GitCommandExecution? = nil) -> Result {
        guard validMessage(message) else {
            return Result(succeeded: false, output: L("Enter a commit message (up to 64 KiB)."))
        }
        let (code, output) = run(repository, ["diff", "--cached", "--quiet", "--exit-code", "--no-ext-diff", "--no-textconv"], timeout: 10)
        guard code == 1 else {
            return code == 0 ? Result(succeeded: false, output: L("Nothing is staged. Stage changes in the terminal first.")) : result(code, output)
        }
        // No -a, pathspec, --amend or hook bypass. Git handles conflicts, hooks,
        // identity and signing normally. Worktree/untracked files stay untouched.
        let response = runCommand(repository, ["commit", "--message", message], timeout: writeTimeout(execute), using: execute)
        return result(response.0, response.1)
    }

    /// Stage complete selected files and commit only those paths. Git's partial
    /// commit index preserves unrelated staged entries, including unborn HEAD.
    public static func commitSelected(repository: String, message: String, paths: [String],
                                      execute: GitCommandExecution? = nil) -> Result {
        guard validMessage(message) else {
            return Result(succeeded: false, output: L("Enter a commit message (up to 64 KiB)."))
        }
        let paths = Set(paths).sorted()
        guard !paths.isEmpty, paths.allSatisfy({ path in
            !path.isEmpty && !path.hasPrefix("/") && !path.contains("\0") &&
                !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." || $0.lowercased() == ".git" })
        }) else {
            return Result(succeeded: false, output: L("Select changed files to commit."))
        }
        do {
            let snapshot = try GitChanges.scan(roots: [repository], cancellation: CommandCancellation())
            let available = Set(snapshot.entries.map(\.path)), selected = Set(paths)
            guard let root = snapshot.repositories.first,
                  selected.isSubset(of: available) else {
                return Result(succeeded: false, output: L("Selected files changed or disappeared. Refresh and select again."))
            }
            guard !snapshot.entries.contains(where: { $0.area == .conflict }) else {
                return Result(succeeded: false, output: L("Resolve repository conflicts before committing."))
            }
            // Literal Git pathspecs still recurse into directories. A file
            // replaced by a directory (or vice versa) cannot be split safely
            // across selected/unselected entries in the same index.
            var scopedPaths = selected
            for path in available {
                var parent = ""
                for component in path.split(separator: "/").dropLast() {
                    parent += (parent.isEmpty ? "" : "/") + component
                    guard available.contains(parent) else { continue }
                    if selected.contains(parent) != selected.contains(path) {
                        return Result(succeeded: false, output: L("Select all paths involved in a file/directory replacement, or use the terminal."))
                    }
                    if selected.contains(parent) {
                        // Address the replacement, not its deleted predecessor.
                        // Git removes the incompatible predecessor itself;
                        // passing both can make --only treat a directory as a gitlink.
                        let type = try FileManager.default.attributesOfItem(atPath: root + "/" + parent)[.type] as? FileAttributeType
                        scopedPaths.remove(type == .typeDirectory ? parent : path)
                    }
                }
            }
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("adby-commit-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: temporary) }
            let pathspec = temporary.appendingPathComponent("paths")
            let scope = ["--pathspec-from-file=" + pathspec.path, "--pathspec-file-nul"]
            func writePathspec(_ paths: Set<String>) throws {
                try Data((paths.sorted().joined(separator: "\0") + "\0").utf8).write(to: pathspec, options: .atomic)
            }
            // A staged deletion (including a rename's old path) is already
            // absent from the index. Git add cannot match it, but commit
            // --only can match it against HEAD.
            let needsStaging = Set(snapshot.entries.filter { $0.area != .staged }.map(\.path))
            let stagingPaths = scopedPaths.intersection(needsStaging)
            var stagingOutput = ""
            if !stagingPaths.isEmpty {
                try writePathspec(stagingPaths)
                let staged = run(root, ["add", "--all"] + scope)
                guard staged.0 == 0 else { return result(staged.0, staged.1) }
                stagingOutput = staged.1
            }
            try writePathspec(scopedPaths)
            // --only excludes unselected index contents. Never use commit -a,
            // reset the index, or bypass hooks to implement checkbox selection.
            let committed = runCommand(root, ["commit", "--only", "--message", message] + scope,
                                       timeout: writeTimeout(execute), using: execute)
            let note = committed.0 == 0 || stagingPaths.isEmpty ? "" :
                L("Automatic staging completed. Inspect the index and HEAD before retrying.") + "\n"
            return result(committed.0, note + stagingOutput + committed.1)
        } catch {
            return Result(succeeded: false, output: safeOutput(error.localizedDescription))
        }
    }

    public static func preparePush(repository: String) throws -> PushTarget {
        let branch: String
        do { branch = try read(repository, ["symbolic-ref", "--quiet", "--short", "HEAD"]) }
        catch { throw Failure(message: L("Push requires a checked-out branch, not detached HEAD.")) }
        let head = try read(repository, ["rev-parse", "--verify", "HEAD"])
        let upstream = try read(repository, ["for-each-ref", "--format=%(upstream:remotename)%00%(upstream:remoteref)",
                                             "refs/heads/" + branch]).components(separatedBy: "\0")
        let remote: String, remoteRef: String, setsUpstream: Bool
        if upstream.count == 2, upstream[0].isEmpty, upstream[1].isEmpty {
            let remotes = try read(repository, ["remote"]).split(separator: "\n").map(String.init)
            guard !remotes.isEmpty else {
                throw Failure(message: L("No remote configured. Add a remote in the terminal before pushing."))
            }
            if remotes.contains("origin") { remote = "origin" }
            else if remotes.count == 1 { remote = remotes[0] }
            else {
                throw Failure(message: L("Multiple remotes and no upstream. Set an upstream in the terminal to choose a target."))
            }
            remoteRef = "refs/heads/" + branch
            setsUpstream = true
        } else {
            guard upstream.count == 2, !upstream[0].isEmpty, upstream[0] != ".",
                  upstream[1].hasPrefix("refs/heads/") else {
                throw Failure(message: L("No remote upstream branch. Set an upstream in the terminal before pushing."))
            }
            remote = upstream[0]; remoteRef = upstream[1]; setsUpstream = false
        }
        let urls = try read(repository, ["remote", "get-url", "--push", "--all", "--", remote])
            .components(separatedBy: "\n")
        guard urls.count == 1, !urls[0].isEmpty else {
            throw Failure(message: L("Multiple push URLs are not supported here. Use the terminal."))
        }
        return PushTarget(repository: repository, branch: branch, remote: remote,
                          remoteRef: remoteRef, head: head, setsUpstream: setsUpstream, pushURL: urls[0])
    }

    public static func push(_ target: PushTarget, skipPrePushHook: Bool,
                            execute: GitCommandExecution? = nil) -> Result {
        do {
            let current = try preparePush(repository: target.repository)
            guard current.branch == target.branch, current.head == target.head,
                  current.remote == target.remote, current.remoteRef == target.remoteRef,
                  current.setsUpstream == target.setsUpstream,
                  current.pushURL == target.pushURL else {
                return Result(succeeded: false, output: L("The branch, HEAD or push target changed. Review and confirm Push again."))
            }
            // Explicit refspec: never push all branches, tags, a different
            // default target, or new commits added after confirmation.
            var arguments = ["-c", "remote.\(target.remote).mirror=false",
                             "push", "--porcelain", "--no-force", "--no-mirror",
                             "--no-follow-tags", "--recurse-submodules=no"]
            if skipPrePushHook { arguments.append("--no-verify") }
            arguments += ["--", target.remote, target.head + ":" + target.remoteRef]
            let response = runCommand(target.repository, arguments, timeout: writeTimeout(execute), using: execute)
            if response.0 == 0, target.setsUpstream {
                // Keep the immutable commit refspec above. `push -u <SHA>:…`
                // cannot set branch tracking. Set it only after a successful
                // push, and do not overwrite a concurrent upstream change.
                let latest = try? preparePush(repository: target.repository)
                if let latest, latest.branch == target.branch, latest.head == target.head,
                   latest.remote == target.remote, latest.remoteRef == target.remoteRef,
                   latest.pushURL == target.pushURL, latest.setsUpstream {
                    let tracking = run(target.repository, ["branch",
                        "--set-upstream-to=" + target.remote + "/" + target.branch, "--", target.branch])
                    if tracking.0 == 0 { return result(response.0, response.1 + tracking.1) }
                }
                return Result(succeeded: true, output: safeOutput(response.1) + "\n" +
                    L("Push succeeded, but upstream could not be set. Check branch tracking before the next push."))
            }
            return result(response.0, response.1)
        } catch {
            return Result(succeeded: false, output: safeOutput(error.localizedDescription))
        }
    }
}
#endif
