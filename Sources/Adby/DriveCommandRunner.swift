#if os(macOS)
import Foundation
import AdbyCore

/// The `adby` CLI lives in the same binary as the app: `Adby open …` runs as a
/// short-lived client, `Adby` with no drive verb starts the GUI.
enum DriveEntrypoint {
    enum Decision: Equatable {
        case gui
        case cli(Result<DriveCommand, DriveCLIError>)
    }

    private static let verbs: Set<String> = ["open", "bind", "unbind", "list", "help", "version"]

    static func decision(from arguments: [String]) -> Decision {
        guard arguments.count > 1 else { return .gui }
        let verb = arguments[1]
        // A mistyped subcommand must not silently start the GUI. Only arguments
        // injected by the system (they start with '-') fall through to the app.
        guard verbs.contains(verb) || verb == "--help" || verb == "-h" || verb == "--version" else {
            if verb.hasPrefix("-") { return .gui }
            return .cli(.failure(.usage("Unknown command: \(verb)\n\n\(DriveCLIParser.usage)")))
        }
        do {
            return .cli(.success(try DriveCLIParser.parse(Array(arguments.dropFirst()))))
        } catch let error as DriveCLIError {
            return .cli(.failure(error))
        } catch {
            return .cli(.failure(.usage(error.localizedDescription)))
        }
    }

    static func run(_ command: DriveCommand) -> Int32 {
        switch command {
        case .help:
            print(DriveCLIParser.usage)
            return DriveExitCode.ok.rawValue
        case .version:
            print("adby drive protocol v\(DriveProtocolVersion.current)")
            return DriveExitCode.ok.rawValue
        case .bind(let alias, let path):
            return bind(alias: alias, path: path)
        case .unbind(let alias):
            return unbind(alias: alias)
        case .list(let json):
            return list(json: json)
        case .open(let options):
            return openCommand(options)
        }
    }

    // MARK: - Commands

    private static func bind(alias: String, path: String) -> Int32 {
        guard let canonical = DrivePathResolver.canonical(path) else {
            return fail(.noProject, "No such directory: \(path)")
        }
        var store = DriveAliasStore.load()
        do {
            let previous = try store.bind(alias: alias, path: canonical)
            if let previous, previous.path != canonical {
                FileHandle.standardError.write(Data("adby: \(alias) was \(previous.path)\n".utf8))
            }
            print("\(alias) → \(canonical)")
            return DriveExitCode.ok.rawValue
        } catch {
            return fail(.badRequest, "Cannot write \(DrivePaths.aliasesURL().path): \(error.localizedDescription)")
        }
    }

    private static func unbind(alias: String) -> Int32 {
        var store = DriveAliasStore.load()
        do {
            guard try store.remove(alias: alias) else {
                return fail(.noProject, "Unknown alias: \(alias)")
            }
            print("Removed \(alias)")
            return DriveExitCode.ok.rawValue
        } catch {
            return fail(.badRequest, "Cannot write \(DrivePaths.aliasesURL().path): \(error.localizedDescription)")
        }
    }

    private static func list(json: Bool) -> Int32 {
        let store = DriveAliasStore.load()
        let entries = store.entries
            .map { alias, entry in
                (alias: alias, path: entry.path,
                 exists: FileManager.default.fileExists(atPath: entry.path),
                 addedAt: entry.addedAt)
            }
            .sorted { $0.alias < $1.alias }
        if json {
            let payload: [String: Any] = [
                "aliases": entries.map {
                    ["alias": $0.alias, "path": $0.path, "exists": $0.exists,
                     "addedAt": ISO8601DateFormatter().string(from: $0.addedAt)]
                }
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload,
                                                      options: [.sortedKeys, .withoutEscapingSlashes]),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return DriveExitCode.ok.rawValue
        }
        if entries.isEmpty { print("No aliases. Use: adby bind <alias> <path>") }
        for entry in entries {
            print("\(entry.alias)\t\(entry.path)\(entry.exists ? "" : "\t(missing)")")
        }
        return DriveExitCode.ok.rawValue
    }

    private static func openCommand(_ open: DriveCLIOpen) -> Int32 {
        let store = DriveAliasStore.load()
        guard let path = DrivePathResolver.resolveTarget(open.target, store: store) else {
            let suffix = open.target.contains("/") ? "" : " (no alias with that name)"
            return fail(.noProject, "No such project: \(open.target)\(suffix)")
        }

        let socket = DrivePaths.socketURL()
        let request = makeRequest(open, path: path)
        var response: DriveResponse?

        if DriveClient.isListening(socket) {
            response = try? DriveClient.send(request, socketURL: socket, timeout: socketTimeout(open))
        }
        if response == nil {
            guard DriveAppLauncher.launch() else {
                return fail(.unreachable, "Cannot launch Adby.")
            }
            guard DriveClient.waitForSocket(socket, timeout: open.timeout) else {
                return fail(.unreachable, "Adby did not start listening within \(Int(open.timeout))s.")
            }
            do {
                response = try DriveClient.send(request, socketURL: socket, timeout: socketTimeout(open))
            } catch DriveClientError.timeout {
                return fail(.timeout, "Adby did not answer within the timeout.")
            } catch {
                return fail(.unreachable, error.localizedDescription)
            }
        }
        guard let response else {
            return fail(.unreachable, "Adby did not answer.")
        }

        if open.json {
            if let data = try? JSONEncoder.drive.encode(response),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } else if response.ok, let result = response.result {
            print(summary(result, command: open.command))
        } else if let error = response.error {
            FileHandle.standardError.write(Data("adby: \(error.message)\n".utf8))
        }

        guard response.ok else {
            return DriveExitCode.forErrorCode(response.error?.code ?? DriveErrorCode.badRequest).rawValue
        }
        return DriveExitCode.ok.rawValue
    }

    // MARK: - Helpers

    private static func makeRequest(_ open: DriveCLIOpen, path: String) -> DriveRequest {
        let terminal: DriveTerminalSpec?
        if open.command != nil || open.cwd != nil || open.tab != nil {
            terminal = DriveTerminalSpec(cwd: open.cwd,
                                         command: open.command,
                                         tab: open.tab ?? (open.command != nil ? .new : nil))
        } else {
            terminal = nil
        }
        let params = DriveOpenParams(
            project: DriveProjectRef(path: path, alias: open.target),
            route: DriveRoute(page: open.page, window: open.window),
            terminal: terminal,
            wait: open.wait,
            focus: open.focus,
            timeoutMs: open.timeoutWasExplicit ? Int(open.timeout * 1000) : (open.wait == .exit ? nil : Int(open.timeout * 1000)))
        return DriveRequest(id: open.requestID ?? UUID().uuidString, method: .open, params: params)
    }

    /// `--wait exit` waits for the command itself, so the default has no bound;
    /// an explicit `--timeout` still applies.
    private static func socketTimeout(_ open: DriveCLIOpen) -> TimeInterval {
        if open.wait == .exit, !open.timeoutWasExplicit { return 86_400 }
        return open.timeout
    }

    private static func summary(_ result: DriveOpenResult, command: String?) -> String {
        var parts = [result.project, result.pageApplied.rawValue]
        if let tab = result.tab {
            parts.append("tab \(tab.state)" + (tab.pid.map { " \($0)" } ?? ""))
        }
        if let code = result.commandExitCode {
            parts.append("command exited \(code)")
        } else if command != nil, result.tab?.state == "exited" {
            parts.append("command exited")
        }
        if let warning = result.warning { parts.append("warning: \(warning)") }
        if let capture = result.capture {
            parts.append(capture.ok ? "captured \(capture.nodeCount ?? 0) nodes" : "capture failed")
        }
        return parts.joined(separator: " · ")
    }

    private static func fail(_ code: DriveExitCode, _ message: String) -> Int32 {
        FileHandle.standardError.write(Data("adby: \(message)\n".utf8))
        return code.rawValue
    }
}

/// Starts the GUI when a drive request arrives with no server running. No
/// AppKit: this runs before `NSApplication` exists.
enum DriveAppLauncher {
    static func launch() -> Bool {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-g", "-a", bundleURL.path]
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch {
                return false
            }
        }
        guard let executable = Bundle.main.executablePath else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = []
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }
}
#endif
