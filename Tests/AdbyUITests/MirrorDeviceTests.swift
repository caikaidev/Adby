#if os(macOS)
import AVFoundation
import XCTest
import AdbyCore
@testable import Adby

/// Opt-in: streams from a connected device through the production session.
/// Sends no input, so the device's state is not changed.
@MainActor
final class MirrorDeviceTests: XCTestCase {
    func testSessionStreamsDecodesAndCleansUp() async throws {
        let serial = ProcessInfo.processInfo.environment["ADBY_MIRROR_DEVICE"] ?? ""
        try XCTSkipIf(serial.isEmpty, "Set ADBY_MIRROR_DEVICE to opt into connected-device mirroring.")
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = PageInspectorModel.augmentedPATH(environment: env)
        func adb(_ args: [String]) -> String {
            String(decoding: PageInspectorModel.run("adb", ["-s", serial] + args, env: env, timeout: 10).1, as: UTF8.self)
        }
        let baseline = adb(["forward", "--list"])
        let session = MirrorSession()
        let layer = session.displayLayer
        layer.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let started = Date()
        session.start(serial: serial, environment: env)
        let scid = try XCTUnwrap(session.scid)
        let name = ScrcpyServer.socketName(scid: scid)
        var firstFrame: TimeInterval?
        for _ in 0..<300 {
            if case .failed(let message) = session.state { XCTFail(message); break }
            if session.hasFrame { firstFrame = Date().timeIntervalSince(started); break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let elapsed = try XCTUnwrap(firstFrame, "no frame within 15 s")
        guard case .running(let size) = session.state else { return XCTFail("state \(session.state)") }
        XCTAssertGreaterThan(size.width, 0)
        XCTAssertLessThanOrEqual(max(size.width, size.height), CGFloat(session.maxSize))
        XCTAssertFalse(session.deviceName.isEmpty)
        XCTAssertFalse(adb(["forward", "--list"]).contains(name), "Forward is removed once both sockets connect")
        let serverArgs = adb(["shell", "ps", "-A", "-o", "ARGS"])
        XCTAssertTrue(serverArgs.contains("scid=" + String(format: "%08x", scid)), "server running on the device")
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertNotEqual(layer.sampleBufferRenderer.status, .failed, "\(String(describing: layer.sampleBufferRenderer.error))")
        var decoded = "n/a"
        if #available(macOS 14.4, *), let buffer = layer.sampleBufferRenderer.displayedPixelBuffer() {
            decoded = "\(CVPixelBufferGetWidth(buffer))×\(CVPixelBufferGetHeight(buffer))"
            XCTAssertEqual(CVPixelBufferGetWidth(buffer), Int(size.width))
            XCTAssertEqual(CVPixelBufferGetHeight(buffer), Int(size.height))
        }
        print("Mirror device \(session.deviceName): video \(Int(size.width))×\(Int(size.height)), first frame \(String(format: "%.2f", elapsed)) s, decoded \(decoded)")

        session.stop(synchronous: true)
        XCTAssertEqual(session.state, .idle)
        var serverGone = false
        for _ in 0..<40 {
            if !adb(["shell", "ps", "-A", "-o", "ARGS"]).contains("scid=" + String(format: "%08x", scid)) { serverGone = true; break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(serverGone, "device server exits after stop")
        XCTAssertEqual(adb(["forward", "--list"]), baseline)
        print("Mirror device cleanup: server exited=\(serverGone), forwards unchanged=\(adb(["forward", "--list"]) == baseline)")
    }

    /// Also opt-in via ADBY_MIRROR_INPUT=1 because it changes the device's foreground app:
    /// opens Settings, then sends BACK through the session's control socket.
    func testControlChannelInjectsKeys() async throws {
        let serial = ProcessInfo.processInfo.environment["ADBY_MIRROR_DEVICE"] ?? ""
        try XCTSkipIf(serial.isEmpty || ProcessInfo.processInfo.environment["ADBY_MIRROR_INPUT"] != "1",
                      "Set ADBY_MIRROR_DEVICE and ADBY_MIRROR_INPUT=1 to opt into device input.")
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = PageInspectorModel.augmentedPATH(environment: env)
        func adb(_ args: [String]) -> String {
            String(decoding: PageInspectorModel.run("adb", ["-s", serial] + args, env: env, timeout: 10).1, as: UTF8.self)
        }
        func focus() -> String {
            adb(["shell", "dumpsys", "window"]).split(whereSeparator: \.isNewline)
                .first { $0.contains("mCurrentFocus=Window") }.map(String.init) ?? ""
        }
        _ = adb(["shell", "am", "start", "-W", "-a", "android.settings.SETTINGS"])
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let before = focus()
        XCTAssertTrue(before.lowercased().contains("settings"), before)
        let session = MirrorSession()
        session.start(serial: serial, environment: env)
        for _ in 0..<300 where !session.hasFrame {
            if case .failed(let message) = session.state { return XCTFail(message) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(session.hasFrame)
        session.press(keycode: 4)
        var after = before
        for _ in 0..<30 where after == before {
            try await Task.sleep(nanoseconds: 100_000_000)
            after = focus()
        }
        session.stop(synchronous: true)
        XCTAssertNotEqual(after, before, "BACK left Settings")
        print("Mirror input: \(before.trimmingCharacters(in: .whitespaces)) → \(after.trimmingCharacters(in: .whitespaces))")
    }
}
#endif
