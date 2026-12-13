#if os(macOS)
import AppKit
import SwiftTerm
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class TerminalFileDropTests: XCTestCase {
    private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard.withUniqueName()
        var draggingSourceOperationMask: NSDragOperation = .copy
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        var draggingFormation: NSDraggingFormation = .none
        var draggedImage: NSImage? { nil }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func resetSpringLoading() {}
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [],
                                    for view: NSView?, classes classArray: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }

    func testDropLifecycleAndSessionExit() throws {
        _ = NSApplication.shared
        let container = ThemedContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 240))
        container.addSubview(LocalProcessTerminalView(frame: container.terminalFrame))
        XCTAssertTrue(container.registeredDraggedTypes.contains(.fileURL))
        let drag = Drag()
        defer { drag.draggingPasteboard.releaseGlobally() }
        XCTAssertTrue(drag.draggingPasteboard.writeObjects([
            URL(fileURLWithPath: "/tmp/hello world.apk") as NSURL,
            URL(fileURLWithPath: "/tmp/中文 folder", isDirectory: true) as NSURL,
        ]))
        var running = true
        var pasted: [String] = []
        container.canPasteFiles = { running }
        container.onPasteFiles = { pasted.append($0) }
        XCTAssertEqual(container.draggingEntered(drag), .copy)
        XCTAssertTrue(container.prepareForDragOperation(drag))
        XCTAssertTrue(container.performDragOperation(drag))
        XCTAssertEqual(pasted, ["'/tmp/hello world.apk' '/tmp/中文 folder' "])
        running = false
        XCTAssertEqual(container.draggingUpdated(drag), [])
        XCTAssertFalse(container.prepareForDragOperation(drag))
        XCTAssertFalse(container.performDragOperation(drag))
        running = true
        drag.draggingSourceOperationMask = .move
        XCTAssertEqual(container.draggingEntered(drag), [])
        XCTAssertFalse(container.performDragOperation(drag))
        drag.draggingSourceOperationMask = .copy
        drag.draggingPasteboard.clearContents()
        drag.draggingPasteboard.setString("not a file", forType: .string)
        XCTAssertFalse(container.performDragOperation(drag))
        XCTAssertEqual(pasted.count, 1)
    }

    func testUnstartedControllerRejectsDrop() {
        let controller = EmbeddedTerminalController()
        let drag = Drag()
        defer { drag.draggingPasteboard.releaseGlobally() }
        drag.draggingPasteboard.writeObjects([URL(fileURLWithPath: "/tmp/file") as NSURL])
        XCTAssertEqual(controller.container.draggingEntered(drag), [])
        XCTAssertFalse(controller.container.performDragOperation(drag))
    }

    func testDropPastesIntoLiveShellWithoutExecutingAndRestoresFocus() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let controller = EmbeddedTerminalController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let drag = Drag()
        defer {
            controller.stop()
            window.close()
            drag.draggingPasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: home)
        }
        window.contentView?.addSubview(controller.container)
        controller.start(directory: home.path,
                         environment: ["SHELL": "/bin/sh", "HOME": home.path, "PATH": "/usr/bin:/bin"],
                         serial: "")
        let terminal = try XCTUnwrap(controller.container.subviews.first as? LocalProcessTerminalView)
        try await Task.sleep(nanoseconds: 100_000_000)
        let paths = ["/tmp/中文 it's a file.apk", "/tmp/another folder"]
        drag.draggingPasteboard.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
        let result = home.appendingPathComponent("result.txt")
        controller.send("printf '%s\\n' > " + (try XCTUnwrap(TerminalFileDrop.text(for: [result]))))
        window.makeFirstResponder(nil)
        XCTAssertTrue(controller.container.performDragOperation(drag))
        XCTAssertTrue(window.firstResponder === terminal)
        // SwiftTerm dispatches paste data asynchronously. No Enter is sent by the drop.
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
        controller.send("\r")
        for _ in 0..<100 {
            if (try? String(contentsOf: result, encoding: .utf8)) == paths.joined(separator: "\n") + "\n" { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), paths.joined(separator: "\n") + "\n")
        controller.stop()
        XCTAssertFalse(controller.container.performDragOperation(drag))
    }

    func testQuotedPathsRoundTripThroughShells() throws {
        let paths = ["/tmp/plain", "/tmp/中文 file.apk", "/tmp/it's a file",
                     "/tmp/$(echo BAD); `echo BAD` $HOME ! * ? [x] \" \\"]
        let text = try XCTUnwrap(TerminalFileDrop.text(for: paths.map { URL(fileURLWithPath: $0) }))
        XCTAssertFalse(text.contains("\n"))
        XCTAssertFalse(text.contains("\r"))
        for shell in ["/bin/zsh", "/bin/bash"] {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-c", "printf '%s\\0' " + text]
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            XCTAssertEqual(String(decoding: data, as: UTF8.self), paths.joined(separator: "\0") + "\0")
        }
    }

    func testRejectsEmptyRemoteAndControlCharacterPaths() {
        XCTAssertNil(TerminalFileDrop.text(for: []))
        XCTAssertNil(TerminalFileDrop.text(for: [URL(string: "https://example.com/file")!]))
        for control in ["\n", "\r", "\t", "\u{1b}", "\u{7f}"] {
            XCTAssertNil(TerminalFileDrop.text(for: [URL(fileURLWithPath: "/tmp/a" + control + "b")]))
        }
    }
}
#endif
