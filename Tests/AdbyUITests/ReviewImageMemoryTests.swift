#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class ReviewImageMemoryTests: XCTestCase {
    private func image(width: Int, height: Int) -> NSImage {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        memset(bitmap.bitmapData!, 170, bitmap.bytesPerRow * height)
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(bitmap)
        return image
    }

    func testCacheHasAHardByteBudgetAndLRUEviction() {
        let source = image(width: 100, height: 100)
        let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let cost = cg.bytesPerRow * cg.height
        let cache = ReviewImageCache(byteLimit: cost * 2)
        cache["a"] = source; cache["b"] = source
        XCTAssertNotNil(cache["a"])
        cache["c"] = source
        XCTAssertNil(cache["b"])
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.byteCount, cost * 2)
        cache["oversized"] = image(width: 1_000, height: 1_000)
        XCTAssertNil(cache["oversized"])
        XCTAssertEqual(cache.count, 2)
        cache.removeAll()
        XCTAssertEqual(cache.byteCount, 0)
    }

    func testManyFullScreenAnnotationsUseSmallThumbnailsWithoutChangingExport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inspector = PageInspectorModel(repository: ReviewRepository(root: root))
        let opened = await inspector.openReviewProject("/example/app")
        XCTAssertTrue(opened)
        let width = 1440, height = 3200
        let source = image(width: width, height: height)
        let png = try reviewFixturePNG(try XCTUnwrap(source.representations.first as? NSBitmapImageRep))
        let bounds = PageInspection.Rect(x: 0, y: 0, width: width, height: height)
        for n in 0..<12 {
            let annotation = DesignReview.Annotation(id: "a-\(n)", category: .layout, severity: .major,
                comment: "Synthetic annotation", target: .init(kind: .region, locator: nil, bounds: bounds), crop: bounds)
            let page = DesignReview.Page(id: "page-\(n)", activity: "com.example.MainActivity", package: "com.example",
                fragments: [], density: 560, screenWidth: width, screenHeight: height,
                screenshot: "page-\(n).png", annotations: [annotation])
            let saved = await inspector.applyReviewChange(.addPage(page, png))
            XCTAssertTrue(saved)
        }
        for page in inspector.review.pages {
            try autoreleasepool {
                let thumbnail = try XCTUnwrap(inspector.thumbnail(for: page.annotations[0], page: page))
                let cg = try XCTUnwrap(thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil))
                XCTAssertLessThanOrEqual(cg.width, 168)
                XCTAssertLessThanOrEqual(cg.height, 128)
            }
        }
        XCTAssertEqual(inspector.reviewImageCache.count, 12, "Thumbnails must not populate the full-page cache")
        XCTAssertLessThan(inspector.reviewImageCache.byteCount, 12 * 168 * 128 * 4 + 4096)
        let page = inspector.review.pages[0]
        let original = try XCTUnwrap(source.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let exported = try XCTUnwrap(ReviewRenderer.annotationPNG(page.annotations[0], screenshot: original))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: exported))
        XCTAssertEqual(bitmap.pixelsWide, width)
        XCTAssertEqual(bitmap.pixelsHigh, height)
        inspector.reviewImageCache.removeAll()
        XCTAssertEqual(inspector.reviewImageCache.count, 0)

        let suite = "ReviewImageMemoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = AdbyModel(reviewRepository: ReviewRepository(root: root.appendingPathComponent("host")),
                              defaults: defaults, monitorsDevices: false)
        defer { model.shutdown(); defaults.removePersistentDomain(forName: suite) }
        let host = NSHostingView(rootView: ScrollView { ReviewTab(inspector: inspector) }
            .foregroundStyle(Theme.text).background(Theme.canvas)
            .environmentObject(model)
            .environmentObject(ACPConnectionModel())
            .environmentObject(TerminalWorkspace())
            .environmentObject(ReviewAgentLoopCoordinator()))
        host.frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 50_000_000)
        let rendered = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rendered)
        XCTAssertGreaterThan(rendered.pixelsWide, 0)
        if let path = ProcessInfo.processInfo.environment["ADBY_RESOURCE_SCREENSHOT"] {
            try reviewFixturePNG(rendered).write(to: URL(fileURLWithPath: path))
        }
    }

    func testThumbnailUsesTheRequestedCropRatherThanTheWholePage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = try XCTUnwrap(image(width: 80, height: 120).representations.first as? NSBitmapImageRep)
        let red = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
        let blue = NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)
        for y in 0..<120 {
            for x in 0..<80 { bitmap.setColor(y < 60 ? red : blue, atX: x, y: y) }
        }
        XCTAssertEqual(try XCTUnwrap(bitmap.colorAt(x: 60, y: 105)).blueComponent, 1, accuracy: 0.01)
        let file = root.appendingPathComponent("crop.png")
        try reviewFixturePNG(bitmap).write(to: file)
        let crop = PageInspection.Rect(x: 0, y: 60, width: 80, height: 60)
        let annotation = DesignReview.Annotation(category: .layout, severity: .major, comment: "Crop",
            target: .init(kind: .region, locator: nil, bounds: crop), crop: crop)
        let thumb = try XCTUnwrap(ReviewRenderer.thumbnail(annotation, url: file))
        let cg = try XCTUnwrap(thumb.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(cg.width, 80)
        XCTAssertEqual(cg.height, 60)
        let pixel = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).colorAt(x: 60, y: 45)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(pixel.blueComponent, pixel.redComponent, "Crop must show the blue bottom half, not the red top half")
    }

    func testLargeReviewCopyKeepsMainActorResponsiveAndReusesThumbnail() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inspector = PageInspectorModel(repository: ReviewRepository(root: root))
        let opened = await inspector.openReviewProject("/example/app")
        XCTAssertTrue(opened)
        let width = 1440, height = 3200
        let source = image(width: width, height: height)
        let png = try reviewFixturePNG(try XCTUnwrap(source.representations.first as? NSBitmapImageRep))
        let bounds = PageInspection.Rect(x: 0, y: 0, width: width, height: height)
        for index in 1...6 {
            let annotation = DesignReview.Annotation(id: "annotation-\(index)", number: index, category: .layout,
                severity: .major, comment: "Test review", target: .init(kind: .region, locator: nil, bounds: bounds), crop: bounds)
            let page = DesignReview.Page(id: "page-\(index)", activity: nil, package: nil, fragments: [], density: nil,
                screenWidth: width, screenHeight: height, screenshot: "page-\(index).png", annotations: [annotation])
            let saved = await inspector.applyReviewChange(.addPage(page, png))
            XCTAssertTrue(saved)
        }
        let page = try XCTUnwrap(inspector.review.pages.first)
        let annotation = try XCTUnwrap(page.annotations.first)
        let thumbnail = try XCTUnwrap(inspector.thumbnail(for: annotation, page: page))
        let board = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { board.releaseGlobally() }
        var finished = false
        var ticks = 0
        var maxGap: TimeInterval = 0
        let start = ProcessInfo.processInfo.systemUptime
        let heartbeat = Task {
            var previous = start
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000)
                let now = ProcessInfo.processInfo.systemUptime
                maxGap = max(maxGap, now - previous)
                if !finished { ticks += 1 }
                previous = now
            }
        }
        await inspector.copyReviewMarkdown(to: board)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        finished = true
        try await Task.sleep(nanoseconds: 20_000_000)
        heartbeat.cancel()
        await heartbeat.value
        print(String(format: "Review copy: %.0f ms total, %.0f ms largest main-actor gap, %d ticks while copying",
                     elapsed * 1_000, maxGap * 1_000, ticks))
        XCTAssertGreaterThan(ticks, 0, "The main actor must run while the real clipboard export encodes")
        XCTAssertTrue(inspector.thumbnail(for: annotation, page: page) === thumbnail)
        XCTAssertTrue(try XCTUnwrap(board.string(forType: .string)).contains("images/ann-6.png"))
    }

    func testCopyReviewTextButtonWorksFromTheNarrowPropertiesTab() async throws {
        let oldLanguage = Localization.shared.language
        Localization.shared.use(.english)
        defer { Localization.shared.use(oldLanguage) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inspector = PageInspectorModel(repository: ReviewRepository(root: root))
        let opened = await inspector.openReviewProject("/example/app")
        XCTAssertTrue(opened)
        let bitmap = try XCTUnwrap(image(width: 100, height: 100).representations.first as? NSBitmapImageRep)
        let bounds = PageInspection.Rect(x: 0, y: 0, width: 100, height: 100)
        let annotation = DesignReview.Annotation(id: "note", number: 1, category: .layout, severity: .major,
            comment: "Make the label bigger", target: .init(kind: .region, locator: nil, bounds: bounds), crop: bounds)
        let saved = await inspector.applyReviewChange(.addPage(
            .init(id: "page", activity: nil, package: nil, fragments: [], density: nil,
                  screenWidth: 100, screenHeight: 100, screenshot: "page.png", annotations: [annotation]),
            try reviewFixturePNG(bitmap)))
        XCTAssertTrue(saved)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let host = NSHostingView(rootView: InspectorSidebar(inspector: inspector, hasProject: false, width: 380, pasteboard: board)
            .font(AppFont.body).frame(width: 380, height: 420)
            .environmentObject(ReviewAgentLoopCoordinator()))
        host.frame = NSRect(x: 0, y: 0, width: 380, height: 420)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 380)
        if let path = ProcessInfo.processInfo.environment["ADBY_REVIEW_COPY_SCREENSHOT"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try reviewFixturePNG(bitmap).write(to: URL(fileURLWithPath: path))
        }
        // Click the copy button in the 36 pt sidebar tab bar, without switching to Annotations.
        let point = host.convert(NSPoint(x: host.bounds.width - 66, y: host.isFlipped ? 18 : host.bounds.height - 18), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while board.string(forType: .string) == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(try XCTUnwrap(board.string(forType: .string)).contains(annotation.comment))
    }
}
#endif
