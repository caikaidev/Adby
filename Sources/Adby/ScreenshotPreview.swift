#if os(macOS)
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AdbyCore

struct ScreenshotPreview: View {
    let shot: AdbyModel.Screenshot
    @ObservedObject var model: AdbyModel
    @State private var copied = false
    @State private var savedURL: URL?
    @State private var error: String?

    private var currentShot: AdbyModel.Screenshot { model.lastScreenshot ?? shot }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L("Screenshot Preview")).font(AppFont.headline)
                Spacer()
                Text("\(Int(currentShot.pixelSize.width)) × \(Int(currentShot.pixelSize.height)) px")
                    .foregroundStyle(Theme.secondaryText)
            }
            Image(nsImage: currentShot.image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(L("Screenshot Preview"))
            if let error = model.screenshotError ?? error {
                Text(error).foregroundStyle(Theme.warning).textSelection(.enabled)
            }
            if let savedURL {
                Text(L("Exported to %@", savedURL.path))
                    .font(AppFont.caption).lineLimit(2).textSelection(.enabled)
            }
            HStack {
                Button(L("Done")) { model.dismissScreenshotFeedback() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if model.isCapturingScreenshot {
                    ProgressView().controlSize(.small)
                }
                Button {
                    error = nil
                    model.refreshScreenshot()
                } label: {
                    Label(L("Refresh"), systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!model.canRefreshScreenshot)
                Button(copied ? L("Copied") : L("Copy Image")) {
                    copied = model.copyScreenshot(currentShot)
                    error = copied ? nil : L("Unable to copy screenshot")
                }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(model.isCapturingScreenshot)
                Button(L("Save…")) { save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(model.isCapturingScreenshot)
            }
        }
        .padding(16)
        .frame(width: 600, height: 620)
        .font(AppFont.body)
        .foregroundStyle(Theme.text)
        .background(Theme.canvas)
        .onChange(of: currentShot.revision) {
            copied = false
            savedURL = nil
            error = nil
        }
    }

    private func save() {
        let shot = currentShot
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = shot.fileName
        panel.directoryURL = savedURL?.deletingLastPathComponent() ?? model.screenshotFolder
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.saveScreenshot(shot, to: url)
            savedURL = url
            error = nil
        } catch {
            self.error = L("Failed to save screenshot: %@", error.localizedDescription)
        }
    }
}
#endif
