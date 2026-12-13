#if os(macOS)
import Foundation

/// What can be proven about the hooks Git will run for one repository.
///
/// Detection deliberately stays inside the selected repository. A configured
/// `core.hooksPath` outside it is never read; in that case Git may still run a
/// hook, so callers must treat the result conservatively instead of claiming
/// there is none.
public enum GitHookAvailability: Equatable, Sendable {
    case none
    case hooks(Set<String>)
    case unknown
}

public enum GitHooks {
    public static let commitNames: Set<String> = [
        "pre-commit", "prepare-commit-msg", "commit-msg", "post-commit",
    ]
    public static let pushNames: Set<String> = ["pre-push"]

    /// Only the selected repository is inspected. Files, symlink targets and
    /// directories outside it are never opened; if the effective hook path
    /// cannot be proven to be inside, the answer is `.unknown`.
    public static func availability(repository: String, names: Set<String>) -> GitHookAvailability {
        guard !repository.isEmpty, repository.hasPrefix("/") else { return .unknown }
        let root = URL(fileURLWithPath: repository).standardizedFileURL.resolvingSymlinksInPath()
        guard isDirectory(root.path) else { return .unknown }

        let configured = read(root.path, ["config", "--get", "--path", "core.hooksPath"])
        if configured.code != 0 {
            // No extension is configured: Git uses $GIT_DIR/hooks. A linked
            // worktree points .git outside the selected directory, so it must
            // stay unknown rather than reading another checkout.
            let dotGit = root.appendingPathComponent(".git")
            guard isDirectory(dotGit.path) else { return .unknown }
            return inspect(dotGit.appendingPathComponent("hooks"), root: root, names: names)
        }
        let value = configured.output.trimmingCharacters(in: .newlines)
        if value == "/dev/null" { return .none }
        guard !value.isEmpty else { return .unknown }

        let expanded = URL(fileURLWithPath: (value as NSString).expandingTildeInPath,
                           relativeTo: value.hasPrefix("/") ? nil : root).standardizedFileURL
        // Reject a clearly external path before touching its metadata. Only a
        // lexically internal symlink is resolved, and it may still turn out to
        // point outside, in which case the answer stays unknown.
        guard isInside(expanded.path, root.path) else { return .unknown }
        let target = expanded.resolvingSymlinksInPath()
        guard isInside(target.path, root.path) else { return .unknown }
        return inspect(target, root: root, names: names)
    }

    private static func inspect(_ directory: URL, root: URL, names: Set<String>) -> GitHookAvailability {
        var isDirectoryValue: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectoryValue) else {
            return .none
        }
        // A hooks path that is not a directory cannot contain executable hooks.
        guard isDirectoryValue.boolValue else { return .none }

        var found: Set<String> = []
        for name in names {
            let candidate = directory.appendingPathComponent(name).resolvingSymlinksInPath()
            // Never follow a hook symlink out of the selected repository.
            guard isInside(candidate.path, root.path) else { return .unknown }
            guard FileManager.default.isExecutableFile(atPath: candidate.path),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: candidate.path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular else { continue }
            found.insert(name)
        }
        return found.isEmpty ? .none : .hooks(found)
    }

    /// Component-aware containment so `/repo-other` never counts as inside
    /// `/repo`.
    static func isInside(_ path: String, _ root: String) -> Bool {
        let path = URL(fileURLWithPath: path).standardizedFileURL.path
        let root = URL(fileURLWithPath: root).standardizedFileURL.path
        if path == root { return true }
        return path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    private static func isDirectory(_ path: String) -> Bool {
        var value: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &value) && value.boolValue
    }

    private static func read(_ repository: String, _ arguments: [String]) -> (code: Int32, output: String) {
        var environment = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
                    "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_PREFIX"] {
            environment.removeValue(forKey: key)
        }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        let result = CommandRunner.run("/usr/bin/git",
            ["--no-pager", "-C", repository] + arguments,
            environment: environment, timeout: 10, maxOutputBytes: 64 * 1_024)
        return (result.0, String(decoding: result.1, as: UTF8.self))
    }
}
#endif
