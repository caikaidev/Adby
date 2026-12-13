#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class InspectorPageClassTests: XCTestCase {
    func testCapturedPageCopiesOnlyClassNamesAndHidesAbsentFragments() async throws {
        Localization.shared.use(.english)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        let pasteboard = NSPasteboard.withUniqueName()
        let inspector = PageInspectorModel(repository: ReviewRepository(root: root.appendingPathComponent("reviews")))
        defer {
            inspector.clearReviewCapture(project: "")
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }

        let adb = root.appendingPathComponent("adb")
        try """
        #!/bin/sh
        case "$*" in
          *"dumpsys activity activities")
            echo 'topResumedActivity=ActivityRecord{123 u0 com.example/.ui.HomeActivity t1}' ;;
          *"dumpsys -t 60 activity top")
            echo '  ACTIVITY com.example/.ui.HomeActivity 123 pid=1'
            if [ "$2" = fragments ]; then
              echo '    ParentFragment{a1} (parent tag=not-a-class)
                  mState=7 mWho=parent
                  mView=android.widget.FrameLayout{b1 V.E...... ........ 0,0-100,100}
                    ChildFragment{a2} (child tag=not-a-class)
                        mState=7 mWho=child
                        mView=android.widget.FrameLayout{b2 V.E...... ........ 0,0-50,50}'
            fi ;;
          *"uiautomator dump"*)
            echo '<hierarchy><node class="android.view.View" bounds="[0,0][100,100]" /></hierarchy>' ;;
        esac
        """.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adb.path)
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let opened = await inspector.openReviewProject(project.path)
        XCTAssertTrue(opened)

        let host = NSHostingView(rootView: InspectorSidebar(inspector: inspector, hasProject: false,
                                                            width: 380, pasteboard: pasteboard)
            .defaultAppStorage(defaults)
            .environmentObject(ReviewAgentLoopCoordinator()))
        host.frame = NSRect(x: 0, y: 0, width: 380, height: 420)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        for serial in ["fragments", "activity-only"] {
            await inspector.capture(serial: serial, projectPath: project.path, sourceRoots: [], package: "",
                                    environment: ["PATH": root.path])
            let deadline = ContinuousClock.now + .seconds(5)
            while (!inspector.fragmentDetailsReady || inspector.capturedSerial != serial), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(inspector.capturedSerial, serial)
            XCTAssertTrue(inspector.fragmentDetailsReady)
            XCTAssertEqual(inspector.fragments.map(\.name), serial == "fragments" ? ["ParentFragment", "ChildFragment"] : [])
            host.layoutSubtreeIfNeeded()

            // Centers of the copy controls in the fixed-width Properties fixture.
            for (x, y, name) in [(228.0, 107.0, "HomeActivity"), (245.0, 135.0, "ParentFragment"),
                                 (237.0, 156.0, "ChildFragment")] {
                pasteboard.clearContents()
                let point = host.convert(NSPoint(x: x, y: host.isFlipped ? y : host.bounds.height - y), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                    window.sendEvent(event)
                }
                let expected = serial == "fragments" || name == "HomeActivity" ? name : nil
                XCTAssertEqual(pasteboard.string(forType: .string), expected)
            }
        }
    }
}
#endif
