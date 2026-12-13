#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

struct ToolchainView: View {
    @AppStorage("adby.adbPath") private var selected = ""
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AdbyModel
    @State private var report = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Android toolchain")).font(AppFont.headline)
            Text("scrcpy-server \(ScrcpyServer.version) · \(ScrcpyServer.devicePath)")
            Text(model.selectedSerial.isEmpty ? L("No device") : model.selectedSerial)
            Divider()
            Text(selected.isEmpty ? "adb · PATH" : selected).textSelection(.enabled)
            Text(report).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if invalid { Text(L("Choose an executable named adb.")).foregroundStyle(Theme.warning) }
            Text(L("Restart the mirror, terminals and Agent to apply a new adb path.")).foregroundStyle(Theme.secondaryText)
            HStack {
                Button(L("Choose adb…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = false
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    invalid = url.lastPathComponent != "adb" || !FileManager.default.isExecutableFile(atPath: url.path)
                        || url.path.contains(":")
                    if !invalid { selected = url.path }
                }
                Button(L("Automatic")) { selected = ""; invalid = false }
                Spacer()
                Button(L("OK")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 500)
        .task(id: selected) {
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = PageInspectorModel.augmentedPATH(environment: environment)
            let output = await Task.detached(priority: .utility) { [environment] in
                let response = CommandRunner.run("/usr/bin/env", ["adb", "version"], environment: environment, timeout: 4)
                return String(decoding: response.1.prefix(1024), as: UTF8.self)
            }.value
            if !Task.isCancelled { report = output }
        }
    }
}
#endif
