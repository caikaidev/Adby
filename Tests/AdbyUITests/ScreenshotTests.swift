#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Adby

@MainActor
final class ScreenshotTests: XCTestCase {
    private func withModel(_ body: (AdbyModel, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "ScreenshotTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("path", forKey: "adby.screenshotCopyMode")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let model = AdbyModel(reviewRepository: ReviewRepository(root: root.appendingPathComponent("reviews")),
                              defaults: defaults, monitorsDevices: false)
        try body(model, root)
    }

    private func png(width: Int = 24, height: Int = 48) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width,
            pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for y in 0..<height {
            for x in 0..<width {
                bitmap.setColor(NSColor(deviceRed: 0.1, green: 0.4, blue: 0.9, alpha: 1), atX: x, y: y)
            }
        }
        return try reviewFixturePNG(bitmap)
    }

    func testCaptureStaysInMemoryAndCloseReleasesSnapshot() throws {
        try withModel { model, root in
            let data = try png()
            let clipboardChange = NSPasteboard.general.changeCount
            model.isCapturingScreenshot = true
            model.finishScreenshot(code: 0, data: data, model: "Example Phone", started: Date())
            let shot = try XCTUnwrap(model.lastScreenshot)
            XCTAssertEqual(shot.data, data)
            XCTAssertEqual(shot.pixelSize, CGSize(width: 24, height: 48))
            XCTAssertTrue(shot.fileName.hasPrefix("Example_Phone_"))
            XCTAssertFalse(model.isCapturingScreenshot)
            XCTAssertFalse(model.canCaptureScreenshot)
            XCTAssertNil(model.screenshotError)
            XCTAssertEqual(NSPasteboard.general.changeCount, clipboardChange)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
            model.dismissScreenshotFeedback()
            XCTAssertNil(model.lastScreenshot)
        }
    }

    func testCopyAndExplicitSavePreserveOriginalPNG() throws {
        try withModel { model, root in
            let data = try png(width: 48, height: 24)
            model.finishScreenshot(code: 0, data: data, model: "Example", started: Date())
            let shot = try XCTUnwrap(model.lastScreenshot)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            XCTAssertTrue(model.copyScreenshot(shot, to: board))
            XCTAssertEqual(board.data(forType: .png), data)
            XCTAssertNil(board.string(forType: .fileURL))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
            let url = root.appendingPathComponent("saved.png")
            try model.saveScreenshot(shot, to: url)
            XCTAssertEqual(try Data(contentsOf: url), data)
            XCTAssertEqual(model.lastScreenshot?.id, shot.id)
            XCTAssertThrowsError(try model.saveScreenshot(shot, to: root.appendingPathComponent("missing/image.png")))
            XCTAssertEqual(model.lastScreenshot?.data, data)
            XCTAssertTrue(model.copyScreenshot(shot, to: board))
            model.dismissScreenshotFeedback()
            XCTAssertEqual(board.data(forType: .png), data)
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
    }

    func testFailuresAndRepeatedCaptures() throws {
        try withModel { model, _ in
            for (code, data) in [(Int32(1), Data("offline".utf8)), (0, Data()),
                                  (0, Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))] {
                model.isCapturingScreenshot = true
                model.finishScreenshot(code: code, data: data, model: "Example", started: Date())
                XCTAssertFalse(model.isCapturingScreenshot)
                XCTAssertNil(model.lastScreenshot)
                XCTAssertNotNil(model.screenshotError)
            }
            let data = try png()
            model.finishScreenshot(code: 0, data: data, model: "Example", started: Date())
            let firstID = try XCTUnwrap(model.lastScreenshot?.id)
            XCTAssertNil(model.screenshotError)
            model.dismissScreenshotFeedback()
            model.finishScreenshot(code: 0, data: data, model: "Example", started: Date())
            XCTAssertNotEqual(model.lastScreenshot?.id, firstID)
        }
    }

    func testRefreshReplacesImageInSamePreviewAndExportsLatestPNG() throws {
        try withModel { model, root in
            model.finishScreenshot(code: 0, data: try png(), model: "Example", started: Date())
            let first = try XCTUnwrap(model.lastScreenshot)
            let data = try png(width: 48, height: 24)
            model.isCapturingScreenshot = true
            XCTAssertFalse(model.canRefreshScreenshot)
            model.finishScreenshot(code: 0, data: data, model: "Example", started: Date(),
                                   refreshingPreviewID: first.id)
            let second = try XCTUnwrap(model.lastScreenshot)
            XCTAssertEqual(second.id, first.id, "Refreshing must not recreate the sheet")
            XCTAssertNotEqual(second.revision, first.revision)
            XCTAssertEqual(second.pixelSize, CGSize(width: 48, height: 24))
            XCTAssertEqual(second.data, data)
            XCTAssertFalse(model.isCapturingScreenshot)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            XCTAssertTrue(model.copyScreenshot(second, to: board))
            XCTAssertEqual(board.data(forType: .png), data)
            let url = root.appendingPathComponent("refreshed.png")
            try model.saveScreenshot(second, to: url)
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
    }

    func testRefreshFailureRetainsImageAndRetrySucceeds() throws {
        try withModel { model, _ in
            model.finishScreenshot(code: 0, data: try png(), model: "Example", started: Date())
            let first = try XCTUnwrap(model.lastScreenshot)
            model.refreshScreenshot() // No connected device.
            XCTAssertNotNil(model.screenshotError)
            XCTAssertEqual(model.lastScreenshot?.revision, first.revision)
            for code: Int32 in [0, 1] {
                model.isCapturingScreenshot = true
                model.finishScreenshot(code: code, data: Data(), model: "Example", started: Date(),
                                       refreshingPreviewID: first.id)
                XCTAssertFalse(model.isCapturingScreenshot)
                XCTAssertNotNil(model.screenshotError)
                XCTAssertEqual(model.lastScreenshot?.data, first.data)
                XCTAssertEqual(model.lastScreenshot?.revision, first.revision)
            }
            model.finishScreenshot(code: 0, data: try png(width: 48, height: 24),
                                   model: "Example", started: Date(), refreshingPreviewID: first.id)
            XCTAssertNil(model.screenshotError)
            XCTAssertNotEqual(model.lastScreenshot?.revision, first.revision)
        }
    }

    func testDismissDuringRefreshDoesNotReopenPreviewOrReportLateFailure() throws {
        try withModel { model, _ in
            for code: Int32 in [0, 1] {
                model.finishScreenshot(code: 0, data: try png(), model: "Example", started: Date())
                let id = try XCTUnwrap(model.lastScreenshot?.id)
                model.isCapturingScreenshot = true
                model.dismissScreenshotFeedback()
                model.refreshScreenshot()
                model.finishScreenshot(code: code, data: try png(), model: "Example", started: Date(),
                                       refreshingPreviewID: id)
                XCTAssertNil(model.lastScreenshot)
                XCTAssertNil(model.screenshotError)
                XCTAssertFalse(model.isCapturingScreenshot)
            }
        }
    }

    func testPreviewRendersPortraitAndLandscape() throws {
        try withModel { model, _ in
            for (width, height) in [(240, 480), (480, 240)] {
                model.finishScreenshot(code: 0, data: try png(width: width, height: height),
                                       model: "Example", started: Date())
                let shot = try XCTUnwrap(model.lastScreenshot)
                let host = NSHostingView(rootView: ScreenshotPreview(shot: shot, model: model))
                host.frame = NSRect(x: 0, y: 0, width: 600, height: 620)
                let window = NSWindow(contentRect: host.frame, styleMask: [.titled],
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                // Pin the backing color space; otherwise the cached pixels follow whatever
                // display profile is attached (wide-gamut monitors shift sRGB 0.1 red to 0).
                window.colorSpace = .sRGB
                window.contentView = host
                defer { window.close() }
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                XCTAssertGreaterThan(bitmap.pixelsWide, 0)
                XCTAssertEqual(bitmap.colorSpace, .sRGB)
                // colorAt tags the color as generic RGB even though the values are sRGB,
                // so read the components as-is instead of converting them again.
                let center = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
                XCTAssertEqual(center.redComponent, 0.1, accuracy: 0.03)
                XCTAssertEqual(center.greenComponent, 0.4, accuracy: 0.03)
                XCTAssertEqual(center.blueComponent, 0.9, accuracy: 0.03)
                if width < height, let path = ProcessInfo.processInfo.environment["ADBY_SCREENSHOT_PREVIEW_IMAGE"] {
                    try reviewFixturePNG(bitmap).write(to: URL(fileURLWithPath: path))
                }
                model.dismissScreenshotFeedback()
            }
        }
    }
}
#endif
