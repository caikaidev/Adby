#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class ImageResourceImportViewTests: XCTestCase {
    func testSheetRendersInBothLanguagesWithoutWritingResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            Localization.shared.use(.english)
            try? FileManager.default.removeItem(at: root)
        }
        try #"plugins { id("com.android.application") }"#.write(
            to: root.appendingPathComponent("build.gradle.kts"), atomically: true, encoding: .utf8)
        for language in [AppLanguage.english, .simplifiedChinese] {
            Localization.shared.use(language)
            let host = NSHostingView(rootView: ImageResourceImportView(
                choices: [WorkspaceDirectoryChoice(path: root.path, origin: .project)]))
            host.frame = NSRect(x: 0, y: 0, width: 540, height: 520)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            XCTAssertGreaterThan(bitmap.pixelsWide, 0)
            XCTAssertGreaterThan(host.fittingSize.height, 200)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("src").path))
        }
    }

    func testSheetRendersMultipleDirectoryChoices() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let other = root.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try #"plugins { id("com.android.application") }"#.write(
            to: other.appendingPathComponent("build.gradle.kts"), atomically: true, encoding: .utf8)
        Localization.shared.use(.english)
        defer { Localization.shared.use(.english) }

        let choices = [
            WorkspaceDirectoryChoice(path: root.path, origin: .project),
            WorkspaceDirectoryChoice(path: other.path, origin: .terminal, tabNumber: 2)
        ]
        let host = NSHostingView(rootView: ImageResourceImportView(choices: choices))
        host.frame = NSRect(x: 0, y: 0, width: 540, height: 560)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 0)
        XCTAssertGreaterThan(host.fittingSize.height, 200)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("src").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent("src").path))
    }
}
#endif
