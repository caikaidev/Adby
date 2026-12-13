#if os(macOS)
import AppKit
import XCTest

/// AppKit controls can synchronously track through mouse-up inside sendEvent.
/// Queue the release first so the nested tracking loop can finish. SwiftUI
/// gestures that don't enter a tracking loop still need the matching release.
@MainActor
func clickFixture(in window: NSWindow, at point: NSPoint) throws {
    let time = ProcessInfo.processInfo.systemUptime
    func event(_ type: NSEvent.EventType) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: time, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
    }
    let down = try event(.leftMouseDown)
    let up = try event(.leftMouseUp)
    NSApp.postEvent(up, atStart: true)
    window.sendEvent(down)
    if let pending = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false),
       pending.windowNumber == up.windowNumber, pending.timestamp == up.timestamp,
       let release = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
        window.sendEvent(release)
    }
}
#endif
