#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

/// Opt-in, read-only collection through the production inspector. Never launches
/// an Android app or writes a screenshot into the user's project.
@MainActor
final class SourceDeviceTests: XCTestCase {
    func testConnectedDeviceCaptureCancellationAndForwardCleanup() async throws {
        let serial = ProcessInfo.processInfo.environment["ADBY_SOURCE_DEVICE"] ?? ""
        try XCTSkipIf(serial.isEmpty, "Set ADBY_SOURCE_DEVICE to opt into connected-device capture.")
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = PageInspectorModel.augmentedPATH(environment: env)
        func forwards() -> String {
            let result = PageInspectorModel.run("adb", ["-s", serial, "forward", "--list"], env: env, timeout: 5)
            return String(decoding: result.1, as: UTF8.self)
        }
        let baseline = forwards()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = PageInspectorModel(repository: ReviewRepository(root: root.appendingPathComponent("reviews")))
        defer { model.cancelInspectorWork() }
        let opened = await model.openReviewProject(root.path)
        XCTAssertTrue(opened)
        await model.capture(serial: serial, projectPath: root.path, sourceRoots: [], package: "", environment: env)
        try await Task.sleep(nanoseconds: 150_000_000)
        model.cancelInspectorWork()
        XCTAssertFalse(model.isCapturing)
        await model.capture(serial: serial, projectPath: root.path, sourceRoots: [], package: "", environment: env)
        for _ in 0..<900 {
            if !model.isCapturing { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertFalse(model.isCapturing)
        XCTAssertNotNil(model.screenshot)
        XCTAssertNotNil(model.snapshot)
        XCTAssertFalse(model.visibleNodes.isEmpty)
        print("Live source capture backend: \(model.backend); visible nodes: \(model.visibleNodes.count)")
        model.cancelInspectorWork()
        for _ in 0..<50 {
            if forwards() == baseline { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(forwards(), baseline, "Only this capture's forwards must be removed.")
        // The temporary source root has no source for the device app. This test
        // proves real capture/cleanup, not device-to-source mapping accuracy.
    }
}
#endif
