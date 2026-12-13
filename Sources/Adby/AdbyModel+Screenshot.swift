#if os(macOS)
import Foundation
import AppKit
import AdbyCore

/// One-shot device screenshots stay in memory until explicitly saved.
extension AdbyModel {
    struct Screenshot: Identifiable {
        let id: UUID
        let revision = UUID()
        let data: Data
        let fileName: String
        let image: NSImage
        let pixelSize: CGSize
    }

    static let defaultScreenshotFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)

    var screenshotFolder: URL {
        UserDefaults.standard.string(forKey: "adby.screenshotFolder")
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Self.defaultScreenshotFolder
    }

    var canCaptureScreenshot: Bool { selectedDeviceReady && !isCapturingScreenshot && lastScreenshot == nil }
    var canRefreshScreenshot: Bool { selectedDeviceReady && !isCapturingScreenshot && lastScreenshot != nil }

    func refreshScreenshot() {
        guard lastScreenshot != nil else { return }
        captureScreenshot(refresh: true)
    }

    func captureScreenshot(refresh: Bool = false) {
        guard !isCapturingScreenshot, refresh == (lastScreenshot != nil) else { return }
        guard selectedDeviceReady else {
            screenshotError = L("The target device is offline; can't take a screenshot")
            return
        }
        isCapturingScreenshot = true
        screenshotError = nil
        let previewID = lastScreenshot?.id
        let serial = selectedSerial
        let model = devices.first { $0.serial == serial }?.model ?? serial
        let env = terminalEnvironment()
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (code, data) = PageInspectorModel.run("adb", ["-s", serial, "exec-out", "screencap", "-p"], env: env, timeout: 20)
            Task { @MainActor [weak self] in
                self?.finishScreenshot(code: code, data: data, model: model, started: started,
                                       refreshingPreviewID: previewID)
            }
        }
    }

    func finishScreenshot(code: Int32, data: Data, model: String, started: Date,
                          refreshingPreviewID: UUID? = nil) {
        isCapturingScreenshot = false
        if let refreshingPreviewID, lastScreenshot?.id != refreshingPreviewID { return }
        guard code == 0, Self.isPNG(data),
              let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else {
            screenshotError = code == 0 ? L("The device returned an invalid screenshot")
                : L("Screenshot failed (exit %@)", code)
            log.error("screenshot", "Capture failed or returned an invalid PNG · exit \(code)")
            return
        }
        let pixels = CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        let image = NSImage(size: pixels)
        image.addRepresentation(bitmap)
        screenshotError = nil
        lastScreenshot = Screenshot(id: refreshingPreviewID ?? UUID(),
                                    data: data, fileName: Self.screenshotFileName(model: model, date: started),
                                    image: image, pixelSize: pixels)
        log.info("screenshot", "\(bitmap.pixelsWide)×\(bitmap.pixelsHigh) · \(data.count) B · \(DiagnosticLog.duration(since: started)) · preview in memory")
    }

    func dismissScreenshotFeedback() {
        lastScreenshot = nil
        screenshotError = nil
    }

    @discardableResult
    func copyScreenshot(_ shot: Screenshot, to board: NSPasteboard = .general) -> Bool {
        board.clearContents()
        return board.setData(shot.data, forType: .png)
    }

    func saveScreenshot(_ shot: Screenshot, to url: URL) throws {
        try shot.data.write(to: url, options: .atomic)
    }

    func openScreenshotFolder() {
        let folder = screenshotFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    func chooseScreenshotFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Choose Screenshot Folder")
        panel.directoryURL = screenshotFolder
        if panel.runModal() == .OK, let url = panel.url {
            UserDefaults.standard.set(url.standardizedFileURL.path, forKey: "adby.screenshotFolder")
            log.info("screenshot", "Screenshot folder: \(url.standardizedFileURL.path)")
            objectWillChange.send()
        }
    }

    nonisolated static func isPNG(_ data: Data) -> Bool {
        data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    nonisolated static func screenshotFileName(model: String, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let safe = model.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        return "\(String(safe))_\(formatter.string(from: date)).png"
    }
}

#endif
