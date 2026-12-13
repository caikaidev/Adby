#if os(macOS)
import AppKit
import XCTest
@testable import Adby

@MainActor
final class DeviceMonitorLifecycleTests: XCTestCase {
    private func monitorPIDs() throws -> Set<Int32> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,ppid=,comm=,args="]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return Set(String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 6, Int32(fields[1]) == getpid(),
                  fields.suffix(2) == ["track-devices", "-l"] else { return nil }
            return Int32(fields[0])
        })
    }

    private func withMonitoringModel(_ body: (AdbyModel, Int32) async throws -> Void) async throws {
        guard PageInspectorModel.findExecutable("adb", environment: ProcessInfo.processInfo.environment) != nil else {
            throw XCTSkip("Requires a local adb executable")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "DeviceMonitorLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let before = try monitorPIDs()
        let model = AdbyModel(reviewRepository: ReviewRepository(root: root),
                              defaults: defaults)
        defer {
            model.shutdown()
            // Clean up even on RED, but never signal another application's adb.
            for pid in (try? monitorPIDs().subtracting(before)) ?? [] { kill(pid, SIGKILL) }
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let started = try monitorPIDs().subtracting(before)
        XCTAssertEqual(started.count, 1)
        let pid = try XCTUnwrap(started.first)
        try await body(model, pid)
    }

    func testRepeatedShutdownStopsMonitor() async throws {
        for _ in 0..<3 {
            try await withMonitoringModel { model, pid in
                model.shutdown()
                model.shutdown()
                XCTAssertEqual(kill(pid, 0), -1, "Shutdown must reap the child before returning")
                try await Task.sleep(nanoseconds: 200_000_000)
                XCTAssertFalse(try monitorPIDs().contains(pid), "Quit must stop its adb monitor")
            }
        }
    }

    func testTerminationNotificationStopsMonitor() async throws {
        try await withMonitoringModel { _, pid in
            NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertFalse(try monitorPIDs().contains(pid))
        }
    }

    func testShutdownDisablesFallbackPolling() async throws {
        try await withMonitoringModel { model, _ in
            model.shutdown()
            model.refreshDevices()
            try await Task.sleep(nanoseconds: 8_500_000_000)
            XCTAssertTrue(try monitorPIDs().isEmpty, "Fallback polling must not restart a stopped monitor")
        }
    }

    func testShutdownDuringReconnectDoesNotLaunchAnotherMonitor() async throws {
        try await withMonitoringModel { model, pid in
            XCTAssertEqual(kill(pid, SIGTERM), 0)
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertFalse(try monitorPIDs().contains(pid))
            model.shutdown()
            try await Task.sleep(nanoseconds: 2_500_000_000)
            XCTAssertTrue(try monitorPIDs().isEmpty, "A pending reconnect must not survive shutdown")
        }
    }
}
#endif
