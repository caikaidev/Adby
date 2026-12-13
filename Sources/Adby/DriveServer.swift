#if os(macOS)
import AppKit
import Foundation
import AdbyCore

/// Serves drive protocol v1 on a Unix domain socket inside the app process.
///
/// All request handling runs on the main actor and is serialised: a second
/// request waits for the first, so two `open` calls cannot interleave project
/// switches or tab creation. Socket I/O runs off the main actor.
@MainActor
final class DriveServer {
    static let shared = DriveServer()

    private weak var model: AdbyModel?
    private weak var terminals: TerminalWorkspace?
    private weak var layout: WorkspacePreferences?
    private weak var panels: WorkspacePanels?
    private var openWindow: ((DriveWindow) -> Void)?

    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private var started = false
    private let cache = DriveResultCache()
    private var inFlight: [String: Task<DriveResponse, Never>] = [:]
    private var lastRequest: Task<Void, Never>?

    private init() {}

    func configure(model: AdbyModel, terminals: TerminalWorkspace,
                   layout: WorkspacePreferences, panels: WorkspacePanels,
                   openWindow: @escaping (DriveWindow) -> Void) {
        self.model = model
        self.terminals = terminals
        self.layout = layout
        self.panels = panels
        self.openWindow = openWindow
    }

    func start() {
        guard !started, model != nil else { return }
        started = true
        let url = DrivePaths.socketURL()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            DiagnosticLog.shared.error("drive", "Cannot create the support directory: \(error.localizedDescription)")
            return
        }
        // We hold the instance lock, so a stale socket file is ours to replace.
        unlink(url.path)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            DiagnosticLog.shared.error("drive", "Cannot create the socket: \(String(cString: strerror(errno)))")
            return
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let path = url.path
        guard path.utf8.count < 104 else {
            DiagnosticLog.shared.error("drive", "Socket path is too long: \(path)")
            close(descriptor)
            return
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(descriptor, 16) == 0 else {
            DiagnosticLog.shared.error("drive", "Cannot listen at \(path): \(String(cString: strerror(errno)))")
            close(descriptor)
            return
        }
        chmod(path, 0o600)
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        listener = descriptor

        let readSource = DispatchSource.makeReadSource(fileDescriptor: descriptor,
                                                       queue: DispatchQueue(label: "adby.drive.accept"))
        readSource.setEventHandler { DriveServer.acceptConnections(descriptor) }
        readSource.setCancelHandler { close(descriptor) }
        source = readSource
        readSource.resume()
        DiagnosticLog.shared.info("drive", "Listening at \(path)")
    }

    func stop() {
        source?.cancel()
        source = nil
        listener = -1
        unlink(DrivePaths.socketURL().path)
        started = false
    }

    // MARK: - Request handling

    /// Decodes and serialises requests. Public for tests.
    func handle(_ payload: Data) async -> DriveResponse {
        let request: DriveRequest
        do {
            request = try DriveWire.decodeRequest(payload)
        } catch {
            return .failure(id: "-", code: DriveErrorCode.badRequest,
                            message: "Malformed request: \(error.localizedDescription)")
        }
        // A retry with the same id must not run twice: join the in-flight request.
        if let running = inFlight[request.id] { return await running.value }
        let previous = lastRequest
        let task = Task { @MainActor in
            _ = await previous?.value
            return await self.perform(request)
        }
        inFlight[request.id] = task
        lastRequest = Task { @MainActor in
            _ = await task.value
            self.inFlight[request.id] = nil
        }
        return await task.value
    }

    private func perform(_ request: DriveRequest) async -> DriveResponse {
        guard request.v == DriveProtocolVersion.current else {
            return .failure(id: request.id, code: DriveErrorCode.unsupported,
                            message: "Protocol v\(request.v) is not supported; this build speaks v1.")
        }
        if let cached = cache.cached(request.id) { return cached }
        let response = await execute(request)
        cache.store(response)
        return response
    }

    private func execute(_ request: DriveRequest) async -> DriveResponse {
        guard request.method == .open else {
            return .failure(id: request.id, code: DriveErrorCode.unsupported,
                            message: "'\(request.method.rawValue)' is not served over the socket.")
        }
        guard let params = request.params else {
            return .failure(id: request.id, code: DriveErrorCode.badRequest, message: "Missing params.")
        }
        guard let model, let terminals, let layout, let panels else {
            return .failure(id: request.id, code: DriveErrorCode.internalError,
                            message: "Adby is still starting.")
        }
        guard !model.driveIsBusy else {
            return .failure(id: request.id, code: DriveErrorCode.busy,
                            message: "A project switch or inspection is in progress.")
        }
        guard let canonical = DrivePathResolver.canonical(params.project.path) else {
            return .failure(id: request.id, code: DriveErrorCode.noProject,
                            message: "No such directory: \(params.project.path)")
        }

        if DrivePathResolver.canonical(model.projectPath, relativeTo: URL(fileURLWithPath: "/")) != canonical {
            let switched = await model.switchProject(to: canonical)
            guard switched else {
                let code = model.driveIsBusy ? DriveErrorCode.busy : DriveErrorCode.internalError
                return .failure(id: request.id, code: code,
                                message: "Could not open \(canonical).")
            }
        }
        // The view's onAppear/onChange is not synchronous (and a request can
        // arrive before the first window appears), so apply the same transitions
        // here. Both calls are idempotent for the same project.
        if terminals.primaryContext?.path != canonical {
            layout.load(projectPath: model.projectPath)
            terminals.configure(projectPath: model.projectPath)
        }
        guard DrivePathResolver.canonical(model.projectPath, relativeTo: URL(fileURLWithPath: "/")) == canonical else {
            return .failure(id: request.id, code: DriveErrorCode.noProject,
                            message: "Adby did not switch to \(canonical).")
        }
        guard let primary = terminals.primaryContext else {
            return .failure(id: request.id, code: DriveErrorCode.noProject,
                            message: "Project has no checkout: \(canonical)")
        }

        let spec = params.terminal ?? DriveTerminalSpec()
        let terminalsAvailable = !model.projectNeedsGit
        if spec.needsTerminal, !terminalsAvailable {
            return .failure(id: request.id, code: DriveErrorCode.needsGit,
                            message: "Terminals require a Git repository. Initialize \(canonical) first.")
        }

        if params.wait == .exit, spec.tab == .reuse {
            return .failure(id: request.id, code: DriveErrorCode.badRequest,
                            message: "--wait exit needs its own tab; drop --tab reuse.")
        }

        let page = params.route?.page ?? .terminal
        // `changes` is a read-only view; every other page shows the shell, so it
        // needs a running tab even when the request does not ask to run anything.
        let needsTab = terminalsAvailable && (spec.needsTerminal || page != .changes)

        var tabState: DriveTabState?
        var commandExit: (Bool, Int32?)?
        if needsTab {
            let tab = startTabIfNeeded(spec: spec, primary: primary, canonical: canonical,
                                       model: model, terminals: terminals, requestID: request.id)
            switch tab {
            case .failed(let response): return response
            case .started(let outcome):
                if params.wait == .exit, let controller = outcome.controller {
                    commandExit = await waitForExit(controller, timeoutMillis: params.timeoutMs)
                    // Re-snapshot: the state captured right after start is `running`.
                    tabState = snapshotState(controller, created: outcome.state.created)
                } else {
                    tabState = outcome.state
                }
            }
        }

        // Page routing.
        var applied = page
        switch page {
        case .terminal:
            layout.mode = .terminal
        case .changes:
            layout.showChanges()
            applied = splitAppliedMode(layout: layout)
        case .split:
            layout.mode = .split
            applied = splitAppliedMode(layout: layout)
        case .logcat:
            layout.mode = .terminal
            panels.logcatVisible = true
        case .mirror:
            layout.mode = .terminal
            model.setMirrorVisible(true)
        case .inspect:
            layout.mode = .terminal
            let started = await model.openPageInspector()
            guard started else {
                return .failure(id: request.id, code: DriveErrorCode.inspectorFailed,
                                message: "Could not start an inspection for \(canonical).")
            }
            applied = .inspect
        }

        if let window = params.route?.window {
            openWindow?(window)
        }

        var capture: DriveCaptureState?
        if params.wait == .capture {
            if model.inspector.snapshot == nil {
                await model.captureInspectorPage()
            }
            if let snapshot = model.inspector.snapshot {
                capture = DriveCaptureState(ok: true, backend: snapshot.backend,
                                            nodeCount: snapshot.windows.reduce(0) { $0 + $1.allNodes.count })
            } else {
                capture = DriveCaptureState(ok: false, message: "No page snapshot was captured.")
            }
        }

        if params.focus ?? true {
            await activate(focusTerminal: page != .changes && page != .inspect)
        }

        if params.wait == .exit, let commandExit, !commandExit.0 {
            return .failure(id: request.id, code: DriveErrorCode.timeout,
                            message: "The command did not exit in time.")
        }

        let result = DriveOpenResult(
            project: canonical,
            repository: model.projectRepositoryRoot,
            page: page,
            pageApplied: applied,
            terminals: terminalsAvailable,
            warning: terminalsAvailable ? nil : "needsGit",
            tab: tabState,
            commandExitCode: commandExit?.1,
            signal: commandExit?.0 == true && commandExit?.1 == nil ? "unknown" : nil,
            capture: capture,
            openTabs: terminals.sessions.count)
        return DriveResponse(id: request.id, result: result)
    }

    // MARK: - Tabs

    private enum TabStart {
        case started(TabOutcome)
        case failed(DriveResponse)
    }

    private struct TabOutcome {
        var state: DriveTabState
        var controller: EmbeddedTerminalController?
    }

    private func startTabIfNeeded(spec: DriveTerminalSpec, primary: CheckoutContext, canonical: String,
                                  model: AdbyModel, terminals: TerminalWorkspace,
                                  requestID: String) -> TabStart {
        let policy = spec.tab ?? (spec.command == nil ? .reuse : .new)
        let cwd = spec.cwd.flatMap { DrivePathResolver.canonical($0) } ?? canonical
        guard DrivePathResolver.canonical(cwd) != nil else {
            return .failed(.failure(id: requestID, code: DriveErrorCode.badRequest,
                                     message: "No such directory: \(spec.cwd ?? "")"))
        }

        if policy == .reuse {
            guard terminals.shellFreeContext == nil, terminals.activeSession.context.path == canonical else {
                return .failed(.failure(id: requestID, code: DriveErrorCode.badRequest,
                                        message: "No selected terminal in this checkout. Use --tab new."))
            }
            let controller = terminals.active
            if let command = spec.command {
                guard controller.isRunning else {
                    return .failed(.failure(id: requestID, code: DriveErrorCode.badRequest,
                                             message: "--tab reuse needs a running shell; use --tab new."))
                }
                controller.send(command + "\r")
                return .started(TabOutcome(state: snapshotState(controller, created: false), controller: nil))
            }
            if controller.isRunning {
                if spec.cwd != nil { controller.changeDirectory(to: cwd) }
                return .started(TabOutcome(state: snapshotState(controller, created: false), controller: nil))
            }
            // A tab exists but its shell is gone: start it in place.
            return startExisting(controller, context: primary, cwd: cwd, spec: spec,
                                 model: model, terminals: terminals, requestID: requestID)
        }

        guard terminals.canAdd else {
            return .failed(.failure(id: requestID, code: DriveErrorCode.limitReached,
                                     message: "The terminal limit (\(terminals.maximumSessions)) is reached."))
        }
        guard let controller = terminals.add(context: primary) else {
            return .failed(.failure(id: requestID, code: DriveErrorCode.limitReached,
                                     message: "The terminal limit (\(terminals.maximumSessions)) is reached."))
        }
        return startExisting(controller, context: primary, cwd: cwd, spec: spec,
                             model: model, terminals: terminals, requestID: requestID)
    }

    private func startExisting(_ controller: EmbeddedTerminalController, context: CheckoutContext,
                               cwd: String, spec: DriveTerminalSpec, model: AdbyModel,
                               terminals: TerminalWorkspace, requestID: String) -> TabStart {
        controller.exitPolicy = spec.command == nil && spec.argv == nil ? .closeTab : .keepTab
        var environment = model.terminalEnvironment(for: context)
        for (key, value) in spec.env ?? [:] { environment[key] = value }
        var argv: [String] = []
        if let explicit = spec.argv, !explicit.isEmpty {
            argv = explicit
        } else if let command = spec.command {
            let shell = environment["SHELL"].flatMap {
                FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil
            } ?? "/bin/zsh"
            argv = [shell, "-lc", command]
        }
        let launch = TerminalLaunch(cwd: cwd, argv: argv, environment: environment,
                                    shellIntegration: argv.isEmpty,
                                    serial: model.deviceSerial(for: context.path))
        do {
            try controller.start(launch)
        } catch {
            if let session = terminals.sessions.first(where: { $0.controller === controller }) {
                terminals.close(session.id)
            }
            return .failed(.failure(id: requestID, code: DriveErrorCode.internalError,
                                     message: error.localizedDescription))
        }
        return .started(TabOutcome(state: snapshotState(controller, created: true), controller: controller))
    }

    private func snapshotState(_ controller: EmbeddedTerminalController, created: Bool) -> DriveTabState {
        switch controller.state {
        case .idle: return DriveTabState(created: created, pid: nil, state: "idle")
        case .starting: return DriveTabState(created: created, pid: controller.pid, state: "starting")
        case .running: return DriveTabState(created: created, pid: controller.pid, state: "running")
        case .exited(let code): return DriveTabState(created: created, pid: nil, state: "exited", exitCode: code)
        }
    }

    // MARK: - Waiting and window state

    /// Polling keeps this free of dangling stream continuations; exit state is
    /// already published on the controller.
    private func waitForExit(_ controller: TerminalBackend, timeoutMillis: Int?) async -> (Bool, Int32?) {
        let deadline = timeoutMillis.map { Date().addingTimeInterval(Double($0) / 1000) } ?? .distantFuture
        while Date() < deadline {
            if case .exited(let code) = controller.state { return (true, code) }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if case .exited(let code) = controller.state { return (true, code) }
        return (false, nil)
    }

    private func splitAppliedMode(layout: WorkspacePreferences) -> DrivePage {
        let width = NSApp.keyWindow?.contentView?.bounds.width
            ?? NSApp.mainWindow?.contentView?.bounds.width
            ?? 0
        guard width > 0, width < WorkspaceFrames.minimumSplitContentWidth else { return .split }
        return layout.lastExclusive == .changes ? .changes : .terminal
    }

    private func activate(focusTerminal: Bool) async {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
        if focusTerminal { terminals?.active.focus() }
        let deadline = Date().addingTimeInterval(1)
        while !NSApp.isActive, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: - Socket plumbing (nonisolated)

    private static func acceptConnections(_ listener: Int32) {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return } // EAGAIN once the backlog is drained
            var noSignal: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async {
                guard let payload = readLine(client) else {
                    close(client)
                    return
                }
                Task { @MainActor in
                    let response = await DriveServer.shared.handle(payload)
                    let encoded = (try? DriveWire.encode(response)) ?? Data()
                    DispatchQueue.global(qos: .userInitiated).async {
                        writeAll(client, encoded)
                        close(client)
                    }
                }
            }
        }
    }

    private static func readLine(_ descriptor: Int32) -> Data? {
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= DriveWire.maximumLineBytes {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
                if data.last == DriveWire.newline { return data }
            } else if count == 0 {
                return data.isEmpty ? nil : data
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return nil
    }

    private static func writeAll(_ descriptor: Int32, _ data: Data) {
        guard !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if written <= 0 {
                    if errno == EINTR { continue }
                    return
                }
                offset += written
            }
        }
    }
}
#endif
