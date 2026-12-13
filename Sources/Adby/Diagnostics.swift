#if os(macOS)
import AppKit
import Foundation
import AdbyCore

/// App-level diagnostics: session header, uncaught-exception hook and the
/// user-facing actions to open or export the log directory for bug reports.
@MainActor
enum Diagnostics {
    static var log: DiagnosticLog { .shared }

    static func startSession() {
        NSSetUncaughtExceptionHandler { exception in
            DiagnosticLog.shared.error("crash", "Uncaught exception \(exception.name.rawValue): \(exception.reason ?? "")\n"
                + exception.callStackSymbols.joined(separator: "\n"))
            DiagnosticLog.shared.flush()
        }
        let info = ProcessInfo.processInfo
        let version = Bundle.main.infoDictionary?["AdbyReleaseVersion"] as? String
            ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? "dev (SwiftPM)"
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        log.info("app", """
            ===== Adby started =====
            Session \(log.sessionID) · version \(version) · pid \(info.processIdentifier)
            macOS \(info.operatingSystemVersionString) · \(arch) · \(info.activeProcessorCount) CPU · memory \(info.physicalMemory / 1_073_741_824) GB
            Executable \(Bundle.main.executablePath ?? CommandLine.arguments.first ?? "?")
            Log directory \(log.directory.path)
            """)
        let env = toolEnvironment()
        DispatchQueue.global(qos: .utility).async {
            var lines = ["PATH=\(env["PATH"] ?? "")"]
            for tool in ["adb", "android", "rg"] {
                lines.append("\(tool): " + (PageInspectorModel.findExecutable(tool, environment: env) ?? "not found"))
            }
            if PageInspectorModel.findExecutable("adb", environment: env) != nil {
                let out = String(decoding: PageInspectorModel.run("adb", ["version"], env: env, timeout: 10).1, as: UTF8.self)
                lines.append("adb version: " + (out.split(separator: "\n").first.map(String.init) ?? "unknown"))
            }
            lines.append("Bundled scrcpy-server \(ScrcpyServer.version): " + (MirrorSession.bundledServerURL?.path ?? "missing"))
            DiagnosticLog.shared.info("app", "Toolchain\n" + lines.joined(separator: "\n"))
        }
    }

    /// Same PATH augmentation as the model, without device-specific variables.
    private static func toolEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = PageInspectorModel.augmentedPATH(environment: env)
        return env
    }

    static func openLogFolder() {
        log.flush()
        try? FileManager.default.createDirectory(at: log.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(log.directory)
    }

    static func revealCurrentLog() {
        log.flush()
        NSWorkspace.shared.activateFileViewerSelecting([log.currentFileURL])
    }

    static func copyLogPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(log.directory.path, forType: .string)
    }

    /// Zips the log directory plus this app's macOS crash reports into one file to attach to a bug report.
    static func exportBundle() {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ADBY-diagnostics-\(stamp.string(from: Date())).zip"
        panel.allowedContentTypes = [.zip]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let target = panel.url else { return }
        log.info("app", "Exporting diagnostic bundle: \(target.path)")
        log.flush()
        let source = log.directory
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.writeBundle(logs: source, to: target)
            Task { @MainActor in
                switch result {
                case .success:
                    log.info("app", "Diagnostic bundle exported: \(target.path)")
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                case .failure(let error):
                    log.error("app", "Failed to export diagnostic bundle: \(error.localizedDescription)")
                    let alert = NSAlert()
                    alert.messageText = L("Failed to export diagnostic bundle")
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }

    nonisolated private static func writeBundle(logs: URL, to target: URL) -> Result<Void, Error> {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("adby-export-\(UUID().uuidString)", isDirectory: true)
        let root = staging.appendingPathComponent(target.deletingPathExtension().lastPathComponent, isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            if fm.fileExists(atPath: logs.path) {
                try fm.copyItem(at: logs, to: root.appendingPathComponent("logs", isDirectory: true))
            }
            let reports = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
            let crashes = (try? fm.contentsOfDirectory(at: reports, includingPropertiesForKeys: nil))?
                .filter { $0.lastPathComponent.hasPrefix("Adby") } ?? []
            if !crashes.isEmpty {
                let dir = root.appendingPathComponent("crash-reports", isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                for url in crashes { try? fm.copyItem(at: url, to: dir.appendingPathComponent(url.lastPathComponent)) }
            }
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            let (code, out) = PageInspectorModel.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", root.path, target.path],
                                                     env: ProcessInfo.processInfo.environment, timeout: 120)
            guard code == 0 else {
                return .failure(PageInspection.ParseErrorBox(L("ditto exit %@: %@", code, String(decoding: out, as: UTF8.self))))
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}
#endif
