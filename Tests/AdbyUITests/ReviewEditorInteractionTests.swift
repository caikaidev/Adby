#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import Combine
import AdbyCore
@testable import Adby

@MainActor
final class ReviewEditorInteractionTests: XCTestCase {
    @MainActor private final class Harness {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AdbyEditorTests-" + UUID().uuidString)
        let inspector: PageInspectorModel
        let host: NSHostingView<AnyView>
        let window: NSWindow

        init(gate: ReviewWriteGate = ReviewWriteGate()) {
            _ = NSApplication.shared
            inspector = PageInspectorModel(repository: ReviewRepository(root: root, beforeWrite: { try gate.check($0) }))
            let bounds = PageInspection.Rect(x: 0, y: 0, width: 100, height: 100)
            inspector.draft = ReviewDraft(id: "example-annotation", isNew: true, pageID: "example-page",
                presentation: .popover, target: .init(kind: .region, locator: nil, bounds: bounds),
                category: .other, severity: .major, expected: "", comment: "", focus: nil, actual: [],
                status: .pending, agentNote: "", crop: bounds, createdAt: Date(timeIntervalSince1970: 1700000000), node: nil)
            host = NSHostingView(rootView: AnyView(AnnotationEditor(inspector: inspector)
                .foregroundStyle(Theme.text).background(Theme.canvas)))
            host.frame = NSRect(x: 0, y: 0, width: 420, height: 360)
            window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
        }

        func prepareStorage() async throws {
            let draft = inspector.draft
            let opened = await inspector.openReviewProject("/example/editor/app")
            XCTAssertTrue(opened)
            let page = DesignReview.Page(id: "example-page", activity: "com.example.MainActivity",
                package: "com.example", fragments: [], density: 320, screenWidth: 100, screenHeight: 100,
                screenshot: "example-page.png", capturedAt: Date(timeIntervalSince1970: 1700000000))
            let added = await inspector.applyReviewChange(.addPage(page, Data([1, 2, 3])))
            XCTAssertTrue(added)
            inspector.draft = draft
        }

        func close() {
            window.close()
            if FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.removeItem(at: root) }
        }
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let editor = view as? NSTextView { return editor }
        return view.subviews.lazy.compactMap { self.textView(in: $0) }.first
    }

    private func settle(_ host: NSView) async throws {
        try await Task.sleep(nanoseconds: 50_000_000)
        host.layoutSubtreeIfNeeded()
    }

    /// Compare the empty tail of the first text line, excluding the entered glyphs/caret.
    private func commentTailPixels(host: NSView, editor: NSTextView) throws -> [UInt32] {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let rect = editor.convert(editor.bounds, to: host)
        let sx = Double(bitmap.pixelsWide) / host.bounds.width
        let sy = Double(bitmap.pixelsHigh) / host.bounds.height
        let top = host.isFlipped ? rect.minY : host.bounds.height - rect.maxY
        let xs = Int((rect.minX + 80) * sx)..<Int((rect.maxX - 10) * sx)
        let ys = Int((top + 3) * sy)..<Int((top + 20) * sy)
        XCTAssertFalse(xs.isEmpty || ys.isEmpty)
        return try ys.flatMap { y in
            try xs.map { x in
                let c = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                return UInt32((c.redComponent * 255).rounded()) << 16
                    | UInt32((c.greenComponent * 255).rounded()) << 8
                    | UInt32((c.blueComponent * 255).rounded())
            }
        }
    }

    func testFirstMarkedTextDoesNotOverlapPlaceholder() async throws {
        let harness = Harness()
        defer { harness.close() }
        try await settle(harness.host)
        let editor = try XCTUnwrap(textView(in: harness.host))
        XCTAssertTrue(harness.window.makeFirstResponder(editor))
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        let firstFrame = try commentTailPixels(host: harness.host, editor: editor)
        if let path = ProcessInfo.processInfo.environment["ADBY_EDITOR_INPUT_SCREENSHOT"] {
            let bitmap = try XCTUnwrap(harness.host.bitmapImageRepForCachingDisplay(in: harness.host.bounds))
            harness.host.cacheDisplay(in: harness.host.bounds, to: bitmap)
            try reviewFixturePNG(bitmap).write(to: URL(fileURLWithPath: path))
        }
        try await settle(harness.host)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "ni")
        editor.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle(harness.host)
        XCTAssertEqual(harness.inspector.draft?.comment, "你")
        let committed = try commentTailPixels(host: harness.host, editor: editor)
        XCTAssertEqual(firstFrame.count, committed.count)
        XCTAssertEqual(zip(firstFrame, committed).filter { $0 != $1 }.count, 0,
                       "The initial IME frame must have the same blank tail as committed text, not placeholder ink")
    }

    func testFirstCommittedCharacterUpdatesDraftAndHidesPlaceholder() async throws {
        let harness = Harness()
        defer { harness.close() }
        try await settle(harness.host)
        let editor = try XCTUnwrap(textView(in: harness.host))
        XCTAssertTrue(harness.window.makeFirstResponder(editor))
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        let firstFrame = try commentTailPixels(host: harness.host, editor: editor)
        try await settle(harness.host)
        XCTAssertEqual(harness.inspector.draft?.comment, "x")
        let committed = try commentTailPixels(host: harness.host, editor: editor)
        XCTAssertEqual(zip(firstFrame, committed).filter { $0 != $1 }.count, 0)
    }

    func testLateSourceSaveDoesNotInterruptNativeIMEInput() async throws {
        let gate = ReviewWriteGate(), harness = Harness(gate: gate)
        defer { harness.close() }
        try await harness.prepareStorage()
        try await settle(harness.host)
        let editor = try XCTUnwrap(textView(in: harness.host))
        XCTAssertTrue(harness.window.makeFirstResponder(editor))
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        let entered = expectation(description: "Source evidence reached disk write")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        gate.onNextWrite {
            entered.fulfill()
            guard release.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
        }
        let hit = DesignReview.SourceHit(kind: "activity", path: "app/MainActivity.kt", line: 3, preview: "class MainActivity")
        let save = Task {
            await harness.inspector.applyReviewChange(.sources(pageID: "example-page", page: [hit],
                                                                fragments: [], annotationID: nil, annotation: []))
        }
        await fulfillment(of: [entered], timeout: 3)
        try await settle(harness.host)
        XCTAssertFalse(harness.inspector.isReviewBusy)
        XCTAssertTrue(harness.window.firstResponder === editor)
        XCTAssertTrue(editor.hasMarkedText())
        editor.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle(harness.host)
        XCTAssertEqual(harness.inspector.draft?.comment, "你")
        release.signal()
        let saved = await save.value
        XCTAssertTrue(saved)
        XCTAssertEqual(harness.inspector.review.pages.first?.sources, [hit])
        XCTAssertEqual(harness.inspector.draft?.comment, "你")
    }

    private func mouseDown(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func assertSingleInput(_ view: NSView, file: StaticString = #filePath, line: UInt = #line) {
        func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
        let views = descendants(view)
        XCTAssertEqual(views.compactMap { $0 as? NSTextView }.filter(\.isEditable).count, 1, file: file, line: line)
        XCTAssertTrue(views.compactMap { $0 as? NSTextField }.filter(\.isEditable).isEmpty, file: file, line: line)
        XCTAssertTrue(views.compactMap { $0 as? NSPopUpButton }.isEmpty, file: file, line: line)
        XCTAssertTrue(views.compactMap { $0 as? NSSegmentedControl }.isEmpty, file: file, line: line)
    }

    func testNewAnnotationHasOnlyOneEditableControl() async throws {
        let harness = Harness()
        defer { harness.close() }
        try await settle(harness.host)
        assertSingleInput(harness.host)
    }

    func testSingleInputEditPreservesLegacyFieldsAndCollectedEvidence() async throws {
        let harness = Harness()
        defer { harness.close() }
        try await harness.prepareStorage()
        harness.inspector.draft?.comment = "Original description"
        harness.inspector.draft?.expected = "16sp"
        harness.inspector.draft?.category = .layout
        harness.inspector.draft?.severity = .blocker
        harness.inspector.draft?.status = .fixed
        harness.inspector.draft?.agentNote = "Earlier agent note"
        harness.inspector.draft?.focus = "textSize"
        harness.inspector.draft?.actual = [.init(key: "textSize", label: "Text size", value: "12sp")]
        let seeded = await harness.inspector.finishReviewEditing()
        XCTAssertTrue(seeded)
        var expected = try XCTUnwrap(harness.inspector.review.annotation("example-annotation"))
        harness.inspector.editAnnotation(expected.id)
        try await settle(harness.host)
        assertSingleInput(harness.host)
        let editor = try XCTUnwrap(textView(in: harness.host))
        XCTAssertTrue(harness.window.makeFirstResponder(editor))
        editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
        editor.insertText("Updated developer instruction", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle(harness.host)
        let saved = await harness.inspector.finishReviewEditing()
        XCTAssertTrue(saved)
        expected.comment = "Updated developer instruction"
        XCTAssertEqual(harness.inspector.review.annotation(expected.id), expected)
        let reopened = try await harness.inspector.reviewRepository.openProject("/example/editor/app")
        XCTAssertEqual(reopened.session.annotation(expected.id), expected)
    }

    func testPopoverRetainsDraftAcrossDeactivationAndSpaceNotifications() async throws {
        let harness = Harness()
        defer { harness.close() }
        try await harness.prepareStorage()
        harness.inspector.draft?.comment = "Keep across Spaces"
        let coordinator = ReviewAnnotationPopover.Coordinator(inspector: harness.inspector)
        let anchor = ReviewAnnotationPopover.AnchorView()
        harness.host.addSubview(anchor)
        coordinator.anchor = anchor
        coordinator.refresh()
        defer { coordinator.disconnect() }
        XCTAssertEqual(coordinator.popover.behavior, .applicationDefined)
        XCTAssertFalse(coordinator.popoverShouldClose(coordinator.popover))
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: harness.window)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await settle(harness.host)
        XCTAssertEqual(harness.inspector.draft?.comment, "Keep across Spaces")
        XCTAssertEqual(harness.inspector.draft?.presentation, .popover)
        XCTAssertEqual(harness.inspector.review.annotationCount, 0)
        // Rebuilding the SwiftUI anchor must not commit or cancel the shared draft.
        coordinator.disconnect()
        coordinator.anchor = anchor
        coordinator.refresh()
        XCTAssertEqual(harness.inspector.draft?.comment, "Keep across Spaces")
    }

    func testOnlyInspectorOutsideClickSavesAndCancelStillDiscards() async throws {
        let harness = Harness()
        defer { harness.close() }
        try await harness.prepareStorage()
        harness.inspector.draft?.comment = "Save this local click"
        let coordinator = ReviewAnnotationPopover.Coordinator(inspector: harness.inspector)
        let anchor = ReviewAnnotationPopover.AnchorView()
        harness.host.addSubview(anchor)
        coordinator.anchor = anchor
        defer { coordinator.disconnect() }
        let otherWindow = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        defer { otherWindow.close() }
        coordinator.handleMouseDown(try mouseDown(in: otherWindow))
        try await settle(harness.host)
        XCTAssertEqual(harness.inspector.draft?.comment, "Save this local click")
        XCTAssertEqual(harness.inspector.review.annotationCount, 0)
        let saved = expectation(description: "Inspector click finishes editor")
        let subscription = harness.inspector.$draft.sink { if $0 == nil { saved.fulfill() } }
        coordinator.handleMouseDown(try mouseDown(in: harness.window))
        await fulfillment(of: [saved], timeout: 3)
        subscription.cancel()
        XCTAssertEqual(harness.inspector.review.annotation("example-annotation")?.comment, "Save this local click")
        XCTAssertTrue(coordinator.popoverShouldClose(coordinator.popover))

        // The same explicit cancel action used by the Escape shortcut must not create another annotation.
        harness.inspector.editAnnotation("example-annotation")
        try await settle(harness.host)
        harness.inspector.draft?.comment = "Discard this change"
        harness.inspector.cancelDraft()
        XCTAssertNil(harness.inspector.draft)
        XCTAssertEqual(harness.inspector.review.annotation("example-annotation")?.comment, "Save this local click")
    }

    func testOutsideClickFailureKeepsPopoverAndRetrySavesOnce() async throws {
        let gate = ReviewWriteGate(), harness = Harness(gate: gate)
        defer { harness.close() }
        try await harness.prepareStorage()
        harness.inspector.draft?.comment = "Retain on disk failure"
        let coordinator = ReviewAnnotationPopover.Coordinator(inspector: harness.inspector)
        let anchor = ReviewAnnotationPopover.AnchorView()
        harness.host.addSubview(anchor)
        coordinator.anchor = anchor
        defer { coordinator.disconnect() }
        gate.setFailure(true)
        let failed = expectation(description: "Write failure reported")
        let subscription = harness.inspector.$reviewSaveState.sink {
            if case .failed = $0 { failed.fulfill() }
        }
        coordinator.handleMouseDown(try mouseDown(in: harness.window))
        await fulfillment(of: [failed], timeout: 3)
        subscription.cancel()
        XCTAssertEqual(harness.inspector.draft?.comment, "Retain on disk failure")
        XCTAssertEqual(harness.inspector.draft?.presentation, .popover)
        XCTAssertFalse(coordinator.popoverShouldClose(coordinator.popover))
        gate.setFailure(false)
        let retry = await harness.inspector.finishReviewEditing()
        XCTAssertTrue(retry)
        XCTAssertNil(harness.inspector.draft)
        XCTAssertEqual(harness.inspector.review.annotationCount, 1)
    }

    func testActualWindowCloseFlushesSheetWithoutScreenshot() async throws {
        let harness = Harness()
        defer { harness.close() }
        try await harness.prepareStorage()
        harness.inspector.draft?.presentation = .sheet
        harness.inspector.draft?.comment = "Save on real window close"
        let observer = ReviewInspectorWindowLifecycle.ObserverView()
        observer.inspector = harness.inspector
        harness.host.addSubview(observer)
        defer { observer.stopObserving() }
        let saved = expectation(description: "Actual window close saves")
        let subscription = harness.inspector.$draft.sink { if $0 == nil { saved.fulfill() } }
        harness.window.close()
        await fulfillment(of: [saved], timeout: 3)
        subscription.cancel()
        XCTAssertEqual(harness.inspector.review.annotation("example-annotation")?.comment, "Save on real window close")
    }

    @MainActor private final class RecordingPopover: NSPopover {
        var showCount = 0
        var closeCount = 0
        var simulatedShown = false
        var duringShow: (() -> Void)?
        override var isShown: Bool { simulatedShown }
        override var positioningRect: NSRect {
            get { .zero }
            set {}
        }
        override func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge) {
            showCount += 1
            if showCount == 1 { duringShow?() }
            simulatedShown = true
        }
        override func close() { closeCount += 1; simulatedShown = false }
    }

    func testPresentationAndTeardownLeaveSwiftUIUpdateBeforeChangingWindows() async throws {
        let harness = Harness()
        defer { harness.close() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let anchor = ReviewAnnotationPopover.AnchorView(frame: window.contentView!.bounds)
        window.contentView = anchor
        window.orderBack(nil)
        XCTAssertTrue(window.isVisible && window.isOnActiveSpace)
        let popover = RecordingPopover()
        let coordinator = ReviewAnnotationPopover.Coordinator(inspector: harness.inspector, popover: popover)
        coordinator.anchor = anchor
        popover.duringShow = {
            // AppKit may synchronously update key-window state while showing a popover.
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        }
        coordinator.refresh()
        XCTAssertEqual(popover.showCount, 0, "updateNSView must not change window focus synchronously")
        try await settle(harness.host)
        XCTAssertEqual(popover.showCount, 1, "Key-window callbacks must not recursively show the popover")
        XCTAssertNotNil(popover.contentViewController)
        let previousCloses = popover.closeCount
        coordinator.disconnect()
        XCTAssertEqual(popover.closeCount, previousCloses, "dismantleNSView must not change key-window state synchronously")
        try await settle(harness.host)
        XCTAssertGreaterThan(popover.closeCount, previousCloses)
        XCTAssertNil(popover.contentViewController)
        XCTAssertNotNil(harness.inspector.draft)
    }

    func testDisconnectedAnchorCancelsQueuedPresentation() async throws {
        let harness = Harness()
        defer { harness.close() }
        let popover = RecordingPopover()
        let coordinator = ReviewAnnotationPopover.Coordinator(inspector: harness.inspector, popover: popover)
        let anchor = ReviewAnnotationPopover.AnchorView()
        harness.host.addSubview(anchor)
        coordinator.anchor = anchor
        coordinator.refresh()
        coordinator.disconnect()
        try await settle(harness.host)
        XCTAssertEqual(popover.showCount, 0)
        XCTAssertNil(popover.contentViewController)
        XCTAssertNotNil(harness.inspector.draft)
    }

    func testNativePopoverRepeatedOpenFocusInputAndClose() async throws {
        let harness = Harness()
        defer { harness.close() }
        let original = try XCTUnwrap(harness.inspector.draft)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 500, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let anchor = ReviewAnnotationPopover.AnchorView(frame: window.contentView!.bounds)
        window.contentView = anchor
        // Do not activate the test app or bring the user's workspace to the foreground.
        window.orderBack(nil)
        try XCTSkipIf(!window.isOnActiveSpace, "Native popover requires an available desktop Space")
        let coordinator = ReviewAnnotationPopover.Coordinator(inspector: harness.inspector)
        coordinator.anchor = anchor
        coordinator.anchorRect = NSRect(x: 200, y: 100, width: 10, height: 10)
        defer { coordinator.disconnect() }
        for _ in 0..<3 {
            harness.inspector.draft = original
            coordinator.refresh()
            try await settle(harness.host)
            XCTAssertTrue(coordinator.popover.isShown)
            let view = try XCTUnwrap(coordinator.popover.contentViewController?.view)
            let editor = try XCTUnwrap(textView(in: view))
            let popoverWindow = try XCTUnwrap(view.window)
            popoverWindow.makeKey()
            XCTAssertTrue(popoverWindow.makeFirstResponder(editor))
            editor.insertText("Native popover input", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle(view)
            XCTAssertEqual(harness.inspector.draft?.comment, "Native popover input")
            coordinator.refresh()
            try await settle(view)
            XCTAssertTrue(coordinator.popover.isShown)
            harness.inspector.cancelDraft()
            coordinator.refresh()
            try await settle(harness.host)
            XCTAssertFalse(coordinator.popover.isShown)
        }
    }
}
#endif
