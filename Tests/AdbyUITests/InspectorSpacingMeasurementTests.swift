#if os(macOS)
import AppKit
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class InspectorSpacingMeasurementTests: XCTestCase {
    /// The card's layout is needed for both the preview and the saved spacing annotation.
    func testMeasuringParentUsesRawBoundsNotScreenshotContent() async throws {
        _ = NSApplication.shared
        Localization.shared.use(.english)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let inspector = PageInspectorModel(repository: ReviewRepository(root: root.appendingPathComponent("reviews")))
        defer {
            inspector.cancelInspectorWork()
            try? FileManager.default.removeItem(at: root)
        }

        let screenshot = root.appendingPathComponent("fixture.png")
        try reviewFixturePNG(cardBitmap()).write(to: screenshot)

        let hierarchy = """
        <hierarchy rotation="0">
          <node index="0" text="" class="android.widget.FrameLayout" bounds="[0,0][2160,4680]">
            <node index="0" text="" class="android.view.View" bounds="[90,562][2070,2094]">
              <node index="0" text="" class="android.view.View" bounds="[912,764][1250,1102]" />
              <node index="1" text="sample.user" class="android.widget.TextView" bounds="[932,1082][1230,1352]" />
            </node>
            <node index="1" class="android.view.View" resource-id="overlay" bounds="[0,0][2160,4680]" />
          </node>
        </hierarchy>
        """
        let adb = root.appendingPathComponent("adb")
        try """
        #!/bin/sh
        case "$*" in
          *"exec-out screencap -p") /bin/cat "$FIXTURE_PNG" ;;
          *"dumpsys activity activities")
            echo 'topResumedActivity=ActivityRecord{123 u0 com.example/.ui.LogoutActivity t1}' ;;
          *"dumpsys -t 60 activity top") echo '' ;;
          *"uiautomator dump"*) /bin/cat "$FIXTURE_XML" ;;
          *"wm density") echo 'Physical density: 900' ;;
          *"wm size") echo 'Physical size: 2160x4680' ;;
          *"font_scale") echo '1.0' ;;
        esac
        """.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adb.path)
        let xml = root.appendingPathComponent("hierarchy.xml")
        try hierarchy.write(to: xml, atomically: true, encoding: .utf8)

        let opened = await inspector.openReviewProject(root.path)
        XCTAssertTrue(opened)
        await inspector.capture(serial: "fixture-device", projectPath: root.path, sourceRoots: [], package: "",
            environment: ["PATH": root.path, "FIXTURE_PNG": screenshot.path, "FIXTURE_XML": xml.path])
        try await waitUntil { inspector.screenshot != nil && !inspector.visibleNodes.isEmpty }

        let avatar = try XCTUnwrap(inspector.visibleNodes.first { $0.bounds?.width == 338 })
        let card = try XCTUnwrap(avatar.parent)
        XCTAssertEqual(card.bounds, PageInspection.Rect(x: 90, y: 562, width: 1980, height: 1532))

        XCTAssertEqual(inspector.displayBounds(of: card), card.bounds)

        XCTAssertTrue(inspector.node(atPixelX: 490, y: 400) === avatar)
        inspector.click(pixelX: 490, y: 400)
        XCTAssertTrue(inspector.selected === avatar)
        inspector.cycleCandidate(by: 1)
        XCTAssertTrue(inspector.selected === card)
        inspector.cycleCandidate(by: 1)
        XCTAssertEqual(inspector.selected?.idName, "overlay")
        inspector.cycleCandidate(by: -2)
        XCTAssertTrue(inspector.selected === avatar)
        inspector.measureTarget = card
        XCTAssertEqual(inspector.measureBounds(of: card)?.y, 562)
        XCTAssertEqual(inspector.measureRelation, .contains)
        let top = try XCTUnwrap(inspector.measureLines.first { $0.axis == .vertical && $0.kind == .leading })
        XCTAssertEqual(top.length, 202)
        XCTAssertEqual(inspector.dp(top.length), "36")

        inspector.beginMeasureAnnotation(line: top)
        try await waitUntil { inspector.draft != nil }
        let target = try XCTUnwrap(inspector.draft?.target)
        XCTAssertEqual(target.bounds, card.bounds)
        XCTAssertEqual(target.screenshotBounds, .init(x: 45, y: 281, width: 990, height: 766))
        XCTAssertEqual(target.measurements.map(\.px), [top.length])
        XCTAssertEqual(target.measurements.first?.y1, top.y1)
        XCTAssertEqual(target.measurements.first?.y2, top.y2)
    }

    private func cardBitmap() -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1080, pixelsHigh: 2340,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        let pixels = bitmap.bitmapData!
        for y in 0..<2340 {
            for x in 0..<1080 {
                let inCard = x >= 45 && x < 1035 && y >= 281 && y < 1047
                let inAvatar = x >= 456 && x < 625 && y >= 382 && y < 551
                let color: (UInt8, UInt8, UInt8) = inAvatar ? (206, 220, 241) : inCard ? (255, 255, 255) : (241, 242, 243)
                let offset = y * bitmap.bytesPerRow + x * 4
                pixels[offset] = color.0
                pixels[offset + 1] = color.1
                pixels[offset + 2] = color.2
                pixels[offset + 3] = 255
            }
        }
        return bitmap
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }
}
#endif
