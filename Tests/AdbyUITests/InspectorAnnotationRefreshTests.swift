#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class InspectorAnnotationRefreshTests: XCTestCase {
    func testRefreshButtonSavesDraftAndKeepsBothPagesInTheSameReview() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = ReviewRepository(root: root.appendingPathComponent("reviews"))
        let inspector = PageInspectorModel(repository: repository)
        defer {
            inspector.cancelInspectorWork()
            try? FileManager.default.removeItem(at: root)
        }
        let adb = root.appendingPathComponent("adb")
        try """
        #!/bin/sh
        case "$*" in
          *"exec-out screencap -p") /bin/cat "$FIXTURE_PNG" ;;
          *"dumpsys activity activities")
            printf 'topResumedActivity=ActivityRecord{123 u0 com.example/.%s t1}\\n' "$FIXTURE_ACTIVITY" ;;
          *"dumpsys -t 60 activity top")
            printf '  ACTIVITY com.example/.%s 123 pid=1\\n' "$FIXTURE_ACTIVITY" ;;
          *"uiautomator dump"*)
            echo '<hierarchy><node class="android.view.View" bounds="[0,0][100,100]" /></hierarchy>' ;;
          *"wm density") echo 'Physical density: 320' ;;
        esac
        """.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adb.path)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(bitmap.bitmapData).update(repeating: 255, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        let screenshot = root.appendingPathComponent("fixture.png")
        try reviewFixturePNG(bitmap).write(to: screenshot)

        let opened = await inspector.openReviewProject(root.path)
        XCTAssertTrue(opened)
        let originalReviewID = inspector.review.id
        func capture(_ page: String) async {
            await inspector.capture(serial: "fixture-device", projectPath: root.path, sourceRoots: [], package: "",
                environment: ["PATH": root.path, "FIXTURE_PNG": screenshot.path, "FIXTURE_ACTIVITY": page])
        }
        await capture("FirstActivity")
        try await waitUntil { inspector.activity?.simpleName == "FirstActivity" && inspector.fragmentDetailsReady }
        XCTAssertNotNil(inspector.screenshot)
        XCTAssertEqual(inspector.status, L("No smaller controls found. Use Annotate and drag to select a region."))
        inspector.annotating = true
        let region = PageInspection.Rect(x: 5, y: 5, width: 30, height: 30)
        inspector.beginRegionAnnotation(region)
        try await waitUntil { inspector.draft != nil }
        inspector.draft?.comment = "First page note, still being edited"

        var clicks = 0
        func button(isAnnotating: Bool, canCapture: Bool) -> some View {
            InspectorAnnotationRefreshButton(isAnnotating: isAnnotating, canCapture: canCapture) {
                clicks += 1
                Task { await capture("SecondActivity") }
            }
            .frame(width: 180, height: 38)
        }
        let host = NSHostingView(rootView: button(isAnnotating: false, canCapture: true))
        host.frame = NSRect(x: 0, y: 0, width: 180, height: 38)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func clickRefresh() async throws {
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()
            let point = host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                window.sendEvent(event)
            }
        }
        try await clickRefresh()
        XCTAssertEqual(clicks, 0, "The extra refresh button is only available in annotation mode")
        host.rootView = button(isAnnotating: true, canCapture: false)
        try await clickRefresh()
        XCTAssertEqual(clicks, 0, "Refresh must not start when capture is unavailable")
        host.rootView = button(isAnnotating: true, canCapture: true)
        try await clickRefresh()
        XCTAssertEqual(clicks, 1)
        try await waitUntil { inspector.activity?.simpleName == "SecondActivity" && inspector.fragmentDetailsReady }

        XCTAssertEqual(inspector.review.id, originalReviewID)
        XCTAssertTrue(inspector.annotating)
        XCTAssertNil(inspector.draft)
        XCTAssertNil(inspector.currentPageID)
        XCTAssertEqual(inspector.review.pages.map(\.annotations.count), [1], "A refresh alone must not add an empty page")

        inspector.beginRegionAnnotation(region)
        try await waitUntil { inspector.draft != nil }
        inspector.draft?.comment = "Second page note"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        await inspector.copyReviewMarkdown(to: board)
        XCTAssertEqual(inspector.review.pages.compactMap(\.activity), ["com.example.FirstActivity", "com.example.SecondActivity"])
        XCTAssertEqual(inspector.review.pages.flatMap(\.annotations).map(\.number), [1, 2])
        let markdown = try XCTUnwrap(board.string(forType: .string))
        XCTAssertTrue(markdown.contains("First page note, still being edited"))
        XCTAssertTrue(markdown.contains("Second page note"))
        XCTAssertTrue(markdown.contains("images/page-2.png"))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }
}
#endif
