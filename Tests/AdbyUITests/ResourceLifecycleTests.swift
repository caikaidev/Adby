#if os(macOS)
import AppKit
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class ResourceLifecycleTests: XCTestCase {
    func testShutdownStopsScriptAndRejectsRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "ResourceLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(root.path, forKey: "adby.projectPath")
        let model = AdbyModel(reviewRepository: ReviewRepository(root: root.appendingPathComponent("reviews")),
                              defaults: defaults, monitorsDevices: false)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let file = root.appendingPathComponent("child.pid")
        let action = ActionConfig(id: "fixture", title: "Fixture",
            command: "/bin/sleep 30 & child=$!; echo $child > '\(file.path)'; wait $child; echo done",
            requiresDevice: false)
        model.runAction(action)
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: file.path) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let pid = try XCTUnwrap(Int32(try String(contentsOf: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { if kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        XCTAssertNotNil(model.runningActionID)
        model.shutdown()
        model.shutdown()
        XCTAssertNil(model.runningActionID)
        let status = CommandRunner.run("/bin/ps", ["-p", "\(pid)", "-o", "stat="],
                                        environment: ProcessInfo.processInfo.environment, timeout: 2)
        XCTAssertTrue(status.1.isEmpty || String(decoding: status.1, as: UTF8.self).contains("Z"))
        model.runAction(action)
        XCTAssertNil(model.runningActionID)
    }

    func testInspectorTimeoutUsesManagedRunner() {
        let start = Date()
        let result = PageInspectorModel.run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 10"],
                                            env: ProcessInfo.processInfo.environment, timeout: 0.1)
        XCTAssertEqual(result.0, CommandRunner.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    func testSelectingNodesPublishesOnlyLatestSearchAndClearsOnProjectChange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "val button = R.id.latest\n".write(to: root.appendingPathComponent("Example.kt"),
                                               atomically: true, encoding: .utf8)
        let inspector = PageInspectorModel(repository: ReviewRepository(root: root.appendingPathComponent("reviews")))
        inspector.clearReviewCapture(project: root.path)
        for n in 0..<100 {
            let id = n == 99 ? "latest" : "obsolete_\(n)"
            let snapshot = try PageInspection.parseUIAutomatorDump("""
                <hierarchy><node resource-id="com.example:id/\(id)" class="android.widget.Button"
                package="com.example" bounds="[0,0][100,100]" /></hierarchy>
                """)
            inspector.selected = try XCTUnwrap(snapshot.nodes(applicationOnly: false).first)
        }
        for _ in 0..<200 {
            if !inspector.isSearching { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(inspector.isSearching)
        XCTAssertTrue(inspector.sources.contains { $0.term.label == "latest" && !$0.matches.isEmpty })
        XCTAssertFalse(inspector.sources.contains { $0.term.label.hasPrefix("obsolete") })
        inspector.searchSources()
        inspector.clearReviewCapture(project: "")
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(inspector.sources.isEmpty)
        XCTAssertFalse(inspector.isSearching)
    }
}
#endif
