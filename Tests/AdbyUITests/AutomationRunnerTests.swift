#if os(macOS)
import AppKit
import XCTest
@testable import AdbyCore
@testable import Adby

@MainActor
final class AutomationRunnerTests: XCTestCase {
    private final class FakeDriver: AutomationDriver {
        var snapshot: PageInspection.Snapshot?
        var screenshotPNG: Data? = Data([0x89, 0x50, 0x4E, 0x47])
        var videoSize = CGSize(width: 1080, height: 1920)
        var snapshotProvider: (() -> PageInspection.Snapshot?)?
        var captureError: AutomationDriverError?
        var captures = 0
        var taps: [(Int, Int)] = []
        var swipes: [(Int, Int, Int, Int, Int)] = []
        var typed: [String] = []

        func capture() async throws {
            captures += 1
            if let captureError { throw captureError }
            if let snapshotProvider { snapshot = snapshotProvider() }
        }

        func tap(x: Int, y: Int) async throws { taps.append((x, y)) }

        func swipe(x: Int, y: Int, toX: Int, toY: Int, durationMs: Int) async throws {
            swipes.append((x, y, toX, toY, durationMs))
        }

        func type(text: String) async throws { typed.append(text) }
    }

    private func node(resourceID: String, text: String = "",
                      bounds: PageInspection.Rect? = .init(x: 0, y: 0, width: 40, height: 20)) -> PageInspection.Node {
        PageInspection.Node(id: 0, className: "android.widget.TextView", resourceID: resourceID, text: text,
                             contentDescription: "", bounds: bounds, hidden: false, depth: 0)
    }

    private func snapshot(_ roots: [PageInspection.Node]) -> PageInspection.Snapshot {
        PageInspection.Snapshot(windows: [PageInspection.Window(id: 0, title: "Main", type: "APPLICATION",
                                                               layer: 0, roots: roots)],
                                boundsKind: .layout, pageKind: .xml, backend: "JDWP View tree")
    }

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private func document(_ steps: [AutomationScript.Step]) -> AutomationScript.Document {
        AutomationScript.Document(name: "smoke", steps: steps)
    }

    func testPassingScenarioWritesEvidenceAndResult() async throws {
        let out = directory()
        defer { try? FileManager.default.removeItem(at: out) }
        let driver = FakeDriver()
        driver.snapshotProvider = { self.snapshot([self.node(resourceID: "com.app:id/title", text: "Settings",
                                                             bounds: .init(x: 0, y: 0, width: 120, height: 40))]) }
        let code = await AutomationRunner.run(document([
            .init(action: .capture),
            .init(action: .dumpTree),
            .init(action: .tap, x: 100, y: 200),
            .init(action: .swipe, x: 10, y: 20, toX: 30, toY: 40, durationMs: 100),
            .init(action: .type, text: "hello"),
            .init(action: .waitFor, durationMs: 10),
            .init(action: .assertExists, resourceID: "com.app:id/title", timeoutMs: 500),
            .init(action: .assertBounds, resourceID: "com.app:id/title", minWidth: 100, maxHeight: 60),
        ]), driver: driver, outputDirectory: out)
        XCTAssertEqual(code, .passed)
        XCTAssertEqual(driver.taps.count, 1)
        XCTAssertEqual(driver.taps.first?.0, 100)
        XCTAssertEqual(driver.taps.first?.1, 200)
        XCTAssertEqual(driver.swipes.count, 1)
        XCTAssertEqual(driver.swipes.first?.2, 30)
        XCTAssertEqual(driver.swipes.first?.4, 100)
        XCTAssertEqual(driver.typed, ["hello"])
        let files = Set(try FileManager.default.contentsOfDirectory(atPath: out.path))
        XCTAssertEqual(files, ["01-capture.png", "02-tree.json", "result.json"])
        let report = try JSONDecoder().decode(AutomationRunner.Report.self,
                                              from: try Data(contentsOf: out.appendingPathComponent("result.json")))
        XCTAssertEqual(report.status, "passed")
        XCTAssertEqual(report.exitCode, 0)
        XCTAssertEqual(report.steps.map(\.status), Array(repeating: "passed", count: 8))
        let tree = try JSONDecoder().decode(SnapshotOracle.Document.self,
                                            from: try Data(contentsOf: out.appendingPathComponent("02-tree.json")))
        XCTAssertEqual(tree.capture.nodeCount, 1)
    }

    func testFailingAssertionStopsBeforeLaterSteps() async throws {
        let out = directory()
        defer { try? FileManager.default.removeItem(at: out) }
        let driver = FakeDriver()
        driver.snapshotProvider = { self.snapshot([self.node(resourceID: "com.app:id/other")]) }
        let code = await AutomationRunner.run(document([
            .init(action: .assertExists, resourceID: "com.app:id/title", timeoutMs: 100),
            .init(action: .tap, x: 5, y: 5),
        ]), driver: driver, outputDirectory: out)
        XCTAssertEqual(code, .assertionFailed)
        XCTAssertTrue(driver.taps.isEmpty, "A failed assertion must not continue into later taps")
        let report = try JSONDecoder().decode(AutomationRunner.Report.self,
                                              from: try Data(contentsOf: out.appendingPathComponent("result.json")))
        XCTAssertEqual(report.status, "failed")
        XCTAssertEqual(report.exitCode, AutomationScript.ExitCode.assertionFailed.rawValue)
        XCTAssertEqual(report.steps.count, 1)
    }

    func testBoundsAssertionReportsTheMeasuredValue() async throws {
        let out = directory()
        defer { try? FileManager.default.removeItem(at: out) }
        let driver = FakeDriver()
        driver.snapshotProvider = { self.snapshot([self.node(resourceID: "com.app:id/small",
                                                             bounds: .init(x: 0, y: 0, width: 10, height: 10))]) }
        let code = await AutomationRunner.run(document([
            .init(action: .assertBounds, resourceID: "com.app:id/small", minWidth: 100),
        ]), driver: driver, outputDirectory: out)
        XCTAssertEqual(code, .assertionFailed)
        let report = try JSONDecoder().decode(AutomationRunner.Report.self,
                                              from: try Data(contentsOf: out.appendingPathComponent("result.json")))
        XCTAssertEqual(report.steps.first?.detail, "width 10 px is below 100 px")
    }

    func testEnvironmentFailureHasItsOwnExitCode() async throws {
        let out = directory()
        defer { try? FileManager.default.removeItem(at: out) }
        let driver = FakeDriver()
        driver.captureError = .environment("No ready ADB device")
        let code = await AutomationRunner.run(document([.init(action: .capture)]),
                                               driver: driver, outputDirectory: out)
        XCTAssertEqual(code, .environmentMissing)
        let report = try JSONDecoder().decode(AutomationRunner.Report.self,
                                              from: try Data(contentsOf: out.appendingPathComponent("result.json")))
        XCTAssertEqual(report.exitCode, AutomationScript.ExitCode.environmentMissing.rawValue)
        XCTAssertEqual(report.steps.first?.detail, "No ready ADB device")
    }

    func testCustomOutputNamesAreUsedButNeverPaths() async throws {
        let out = directory()
        defer { try? FileManager.default.removeItem(at: out) }
        let driver = FakeDriver()
        driver.snapshotProvider = { self.snapshot([]) }
        let code = await AutomationRunner.run(document([
            .init(action: .capture, output: "home.png"),
            .init(action: .dumpTree, output: "home.json"),
        ]), driver: driver, outputDirectory: out)
        XCTAssertEqual(code, .passed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("home.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("home.json").path))
        XCTAssertFalse(AutomationFileName.isSafe("../home.png"))
        XCTAssertFalse(AutomationFileName.isSafe("a/b.png"))
        XCTAssertTrue(AutomationFileName.isSafe("home-01.png"))
    }

    func testLauncherOnlyRunsForExplicitOptIn() {
        XCTAssertNil(AutomationLauncher.scriptURL(environment: [:]))
        XCTAssertNotNil(AutomationLauncher.scriptURL(environment: ["ADBY_AUTOMATION": "/tmp/x.json"]))
        let script = URL(fileURLWithPath: "/tmp/smoke.json")
        let out = AutomationLauncher.defaultOutputDirectory(script: script,
                                                          environment: ["ADBY_AUTOMATION_OUT": "/tmp/out"])
        XCTAssertEqual(out.path, "/tmp/out")
        let derived = AutomationLauncher.defaultOutputDirectory(script: script, environment: [:])
        XCTAssertTrue(derived.path.contains("Adby/Automation/smoke-"), derived.path)
    }
}
#endif
