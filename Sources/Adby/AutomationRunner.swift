#if os(macOS)
import AppKit
import Foundation
import AdbyCore

/// What a scenario can drive. Tests use a fake; the app uses `ModelAutomationDriver`.
@MainActor
protocol AutomationDriver: AnyObject {
    var snapshot: PageInspection.Snapshot? { get }
    var screenshotPNG: Data? { get }
    var videoSize: CGSize { get }
    func capture() async throws
    func tap(x: Int, y: Int) async throws
    func swipe(x: Int, y: Int, toX: Int, toY: Int, durationMs: Int) async throws
    func type(text: String) async throws
}

enum AutomationDriverError: Error, LocalizedError {
    case environment(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .environment(let message): return message
        case .unsupported(let message): return message
        }
    }

    var isEnvironment: Bool {
        if case .environment = self { return true }
        return false
    }
}

/// Runs a validated scenario step by step and always writes `result.json`.
/// Stops at the first failing assertion: later taps against an unexpected screen
/// would produce misleading evidence.
@MainActor
enum AutomationRunner {
    struct StepReport: Codable, Equatable {
        var index: Int
        var action: String
        var status: String
        var detail: String
    }

    struct Report: Codable, Equatable {
        var name: String
        var status: String
        var exitCode: Int32
        var steps: [StepReport]
    }

    static func run(_ document: AutomationScript.Document, driver: AutomationDriver,
                     outputDirectory: URL) async -> AutomationScript.ExitCode {
        var reports: [StepReport] = []
        var exit = AutomationScript.ExitCode.passed
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        } catch {
            return finish(.environmentMissing, document: document, reports: reports,
                          outputDirectory: outputDirectory, message: "Cannot create the output folder: \(error.localizedDescription)")
        }

        for (index, step) in document.steps.enumerated() {
            do {
                let detail = try await perform(step, index: index, driver: driver, outputDirectory: outputDirectory)
                reports.append(StepReport(index: index, action: step.action.rawValue, status: "passed", detail: detail))
            } catch {
                let isEnvironment = (error as? AutomationDriverError)?.isEnvironment ?? false
                reports.append(StepReport(index: index, action: step.action.rawValue, status: "failed",
                                          detail: error.localizedDescription))
                exit = isEnvironment ? .environmentMissing : .assertionFailed
                break
            }
        }
        write(Report(name: document.name, status: exit == .passed ? "passed" : "failed",
                     exitCode: exit.rawValue, steps: reports), to: outputDirectory)
        DiagnosticLog.shared.info("automation", "Scenario \(document.name): \(exit == .passed ? "passed" : "failed") · \(reports.count)/\(document.steps.count) steps")
        return exit
    }

    private static func finish(_ exit: AutomationScript.ExitCode, document: AutomationScript.Document,
                               reports: [StepReport], outputDirectory: URL, message: String) -> AutomationScript.ExitCode {
        var reports = reports
        reports.append(StepReport(index: -1, action: "setup", status: "failed", detail: message))
        write(Report(name: document.name, status: "failed", exitCode: exit.rawValue, steps: reports),
              to: outputDirectory)
        return exit
    }

    private static func perform(_ step: AutomationScript.Step, index: Int, driver: AutomationDriver,
                                outputDirectory: URL) async throws -> String {
        switch step.action {
        case .capture:
            try await driver.capture()
            guard let png = driver.screenshotPNG, !png.isEmpty else {
                throw AutomationDriverError.environment("The capture produced no screenshot")
            }
            let name = step.output ?? String(format: "%02d-capture.png", index + 1)
            try write(png, name: name, to: outputDirectory)
            return name
        case .dumpTree:
            guard let snapshot = driver.snapshot else {
                throw AutomationDriverError.environment("No View tree: capture the page first")
            }
            let data = try SnapshotOracle.encode(snapshot)
            let name = step.output ?? String(format: "%02d-tree.json", index + 1)
            try write(data, name: name, to: outputDirectory)
            return name
        case .tap:
            try await driver.tap(x: step.x ?? 0, y: step.y ?? 0)
            return "tapped (\(step.x ?? 0), \(step.y ?? 0))"
        case .swipe:
            try await driver.swipe(x: step.x ?? 0, y: step.y ?? 0, toX: step.toX ?? 0, toY: step.toY ?? 0,
                                   durationMs: step.durationMs ?? 200)
            return "swiped (\(step.x ?? 0), \(step.y ?? 0)) → (\(step.toX ?? 0), \(step.toY ?? 0))"
        case .type:
            try await driver.type(text: step.text ?? "")
            return "typed \(step.text?.count ?? 0) chars"
        case .waitFor:
            try await Task.sleep(nanoseconds: UInt64(step.durationMs ?? 0) * 1_000_000)
            return "waited \(step.durationMs ?? 0) ms"
        case .assertExists:
            guard let node = try await waitForNode(step, driver: driver) else {
                throw assertion("\(describe(step)) was not found")
            }
            return "found \(node.simpleClassName) \(node.resourceID)"
        case .assertBounds:
            guard let node = try await waitForNode(step, driver: driver), let bounds = node.bounds else {
                throw assertion("\(describe(step)) has no bounds")
            }
            if let min = step.minWidth, bounds.width < min {
                throw assertion("width \(bounds.width) px is below \(min) px")
            }
            if let min = step.minHeight, bounds.height < min {
                throw assertion("height \(bounds.height) px is below \(min) px")
            }
            if let max = step.maxWidth, bounds.width > max {
                throw assertion("width \(bounds.width) px is above \(max) px")
            }
            if let max = step.maxHeight, bounds.height > max {
                throw assertion("height \(bounds.height) px is above \(max) px")
            }
            return "\(bounds.width)×\(bounds.height) px"
        }
    }

    private struct AssertionFailure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static func assertion(_ message: String) -> Error { AssertionFailure(message: message) }

    private static func describe(_ step: AutomationScript.Step) -> String {
        if let identifier = step.resourceID, !identifier.isEmpty { return identifier }
        if let text = step.text, !text.isEmpty { return "\"\(text)\"" }
        return step.action.rawValue
    }

    /// Polls the device tree, re-capturing between attempts: an animation or
    /// network response may not have landed when the previous step returned.
    private static func waitForNode(_ step: AutomationScript.Step,
                                    driver: AutomationDriver) async throws -> PageInspection.Node? {
        let deadline = Date().addingTimeInterval(Double(step.timeoutMs ?? 2_000) / 1000)
        while true {
            if let node = match(step, in: driver.snapshot) { return node }
            guard Date() < deadline else { return nil }
            try await Task.sleep(nanoseconds: 200_000_000)
            try await driver.capture()
        }
    }

    private static func match(_ step: AutomationScript.Step, in snapshot: PageInspection.Snapshot?) -> PageInspection.Node? {
        guard let snapshot else { return nil }
        let nodes = snapshot.nodes(applicationOnly: true).filter(\.isVisible)
        if let identifier = step.resourceID, !identifier.isEmpty {
            return nodes.first { $0.resourceID == identifier || $0.idName == identifier }
        }
        if let text = step.text, !text.isEmpty {
            return nodes.first { $0.text.contains(text) || $0.contentDescription.contains(text) }
        }
        return nil
    }

    private static func write(_ data: Data, name: String, to directory: URL) throws {
        guard AutomationFileName.isSafe(name) else {
            throw AutomationDriverError.unsupported("Refusing to write \(name): file names only")
        }
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    private static func write(_ report: Report, to directory: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(report) else { return }
        try? data.write(to: directory.appendingPathComponent("result.json"), options: .atomic)
    }
}

enum AutomationFileName {
    static func isSafe(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 120 && !name.hasPrefix(".")
            && !name.contains("/") && !name.contains("\\") && !name.contains("..")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }
}

/// Opt-in at launch: `ADBY_AUTOMATION=<script.json>` plus a debug build (or the
/// explicit `ADBY_AUTOMATION_ALLOW_RELEASE=1` escape hatch for local builds).
/// The app runs the scenario, writes the folder from `ADBY_AUTOMATION_OUT` and
/// exits with `AutomationScript.ExitCode`.
@MainActor
enum AutomationLauncher {
    static func scriptURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let path = environment["ADBY_AUTOMATION"], !path.isEmpty else { return nil }
        guard _isDebugAssertConfiguration() || environment["ADBY_AUTOMATION_ALLOW_RELEASE"] == "1" else {
            DiagnosticLog.shared.warning("automation", "Ignored ADBY_AUTOMATION outside a debug build")
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    static func defaultOutputDirectory(script: URL,
                                       environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment["ADBY_AUTOMATION_OUT"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Adby/Automation", isDirectory: true)
        let name = script.deletingPathExtension().lastPathComponent
        return base.appendingPathComponent("\(name)-\(timestamp())", isDirectory: true)
    }

    static func runIfRequested(model: AdbyModel) async {
        guard let script = scriptURL() else { return }
        let output = defaultOutputDirectory(script: script)
        do {
            let document = try AutomationScript.parse(try Data(contentsOf: script))
            await prepare(model)
            let code = await AutomationRunner.run(document, driver: ModelAutomationDriver(model: model),
                                                  outputDirectory: output)
            DiagnosticLog.shared.info("automation", "Output: \(output.path)")
            DiagnosticLog.shared.flush()
            exit(code.rawValue)
        } catch {
            try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let report = AutomationRunner.Report(name: script.lastPathComponent, status: "failed",
                                                 exitCode: AutomationScript.ExitCode.invalidScript.rawValue,
                                                 steps: [.init(index: -1, action: "parse", status: "failed",
                                                               detail: error.localizedDescription)])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            if let data = try? encoder.encode(report) {
                try? data.write(to: output.appendingPathComponent("result.json"), options: .atomic)
            }
            DiagnosticLog.shared.error("automation", "Invalid script: \(error.localizedDescription)")
            DiagnosticLog.shared.flush()
            exit(AutomationScript.ExitCode.invalidScript.rawValue)
        }
    }

    /// Honors the same project/device environment the embedded terminal exposes,
    /// then waits for device discovery: a freshly launched app has not listed
    /// devices yet, and a scenario must not race that.
    private static func prepare(_ model: AdbyModel) async {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["ADBY_PROJECT_DIR"], !path.isEmpty, model.projectPath != path {
            _ = await model.switchProject(to: path)
        }
        if let serial = environment["ADBY_DEVICE_SERIAL"], !serial.isEmpty, model.selectedSerial != serial {
            model.chooseDevice(serial)
        }
        let deadline = Date().addingTimeInterval(30)
        while !model.selectedDeviceReady {
            guard Date() < deadline else { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        if !model.mirrorVisible { model.toggleMirrorPane() }
    }

    private static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

@MainActor
final class ModelAutomationDriver: AutomationDriver {
    private let model: AdbyModel

    init(model: AdbyModel) { self.model = model }

    var snapshot: PageInspection.Snapshot? { model.inspector.snapshot }
    var screenshotPNG: Data? { model.inspector.screenshotData.isEmpty ? nil : model.inspector.screenshotData }
    var videoSize: CGSize { model.mirror.videoSize }

    func capture() async throws {
        guard model.selectedDeviceReady else {
            throw AutomationDriverError.environment("No ready ADB device")
        }
        guard !model.projectPath.isEmpty else {
            throw AutomationDriverError.environment("No project selected")
        }
        if !model.inspector.reviewReady
            || ReviewProject.normalizedPath(model.projectPath) != model.inspector.review.project {
            guard await model.inspector.startInspectorReview(projectPath: model.projectPath) else {
                throw AutomationDriverError.environment("Cannot open a design review for the project: \(model.inspector.status)")
            }
        }
        await model.inspector.capture(serial: model.selectedSerial, projectPath: model.projectPath,
                                      sourceRoots: [model.projectPath] + model.config.resolvedSourceRoots(projectRoot: model.projectPath),
                                      package: model.selectedPackageName,
                                      environment: model.terminalEnvironment())
        // capture() dispatches its jobs and returns; the tree lands later.
        let deadline = Date().addingTimeInterval(30)
        while model.inspector.isCapturing || (model.inspector.snapshot == nil && Date() < deadline) {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard model.inspector.snapshot != nil else {
            throw AutomationDriverError.environment("Capture failed: \(model.inspector.status)")
        }
    }

    func tap(x: Int, y: Int) async throws {
        try await ensureMirror()
        let position = try position(x: x, y: y)
        model.mirror.send(MirrorProtocol.injectTouch(action: .down, position: position, pressure: 1,
                                                     buttons: MirrorProtocol.primaryButton))
        model.mirror.send(MirrorProtocol.injectTouch(action: .up, position: position, pressure: 0, buttons: 0))
    }

    func swipe(x: Int, y: Int, toX: Int, toY: Int, durationMs: Int) async throws {
        try await ensureMirror()
        let start = try position(x: x, y: y)
        let end = try position(x: toX, y: toY)
        model.mirror.send(MirrorProtocol.injectTouch(action: .down, position: start, pressure: 1,
                                                     buttons: MirrorProtocol.primaryButton))
        let steps = max(2, durationMs / 16)
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let point = MirrorProtocol.Position(x: Int32(CGFloat(start.x) + CGFloat(end.x - start.x) * t),
                                                y: Int32(CGFloat(start.y) + CGFloat(end.y - start.y) * t),
                                                width: start.width, height: start.height)
            model.mirror.send(MirrorProtocol.injectTouch(action: .move, position: point, pressure: 1,
                                                         buttons: MirrorProtocol.primaryButton))
            try await Task.sleep(nanoseconds: UInt64(durationMs) * 1_000_000 / UInt64(steps))
        }
        model.mirror.send(MirrorProtocol.injectTouch(action: .up, position: end, pressure: 0, buttons: 0))
    }

    func type(text: String) async throws {
        try await ensureMirror()
        model.mirror.send(MirrorProtocol.injectText(text))
    }

    /// The mirror starts asynchronously; an input step must wait for its size
    /// instead of failing the whole scenario on a slow first connect.
    private func ensureMirror() async throws {
        let deadline = Date().addingTimeInterval(15)
        while model.mirror.videoSize.width <= 0 {
            guard Date() < deadline else {
                throw AutomationDriverError.environment("The mirror did not start; check the device connection")
            }
            if !model.mirrorVisible { model.toggleMirrorPane() }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// Scenario coordinates are device pixels, the same space as tree bounds.
    /// The mirror's video stream may be scaled, so map into video coordinates.
    private func position(x: Int, y: Int) throws -> MirrorProtocol.Position {
        let video = model.mirror.videoSize
        guard video.width > 0, video.height > 0 else {
            throw AutomationDriverError.environment("The mirror is not running; open the mirror column first")
        }
        let space = model.inspector.snapshot?.coordinateSpace
        let deviceWidth = space?.width ?? Int(video.width)
        let deviceHeight = space?.height ?? Int(video.height)
        guard x >= 0, y >= 0, x < deviceWidth, y < deviceHeight else {
            throw AutomationDriverError.unsupported("Tap (\(x), \(y)) is outside the \(deviceWidth)×\(deviceHeight) page")
        }
        let width = UInt16(min(max(video.width, 1), 65535))
        let height = UInt16(min(max(video.height, 1), 65535))
        let scaledX = Int((CGFloat(x) * video.width / CGFloat(deviceWidth)).rounded())
        let scaledY = Int((CGFloat(y) * video.height / CGFloat(deviceHeight)).rounded())
        return MirrorProtocol.Position(x: Int32(min(max(scaledX, 0), Int(width) - 1)),
                                       y: Int32(min(max(scaledY, 0), Int(height) - 1)),
                                       width: width, height: height)
    }
}
#endif
