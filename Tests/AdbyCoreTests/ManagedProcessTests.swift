#if os(macOS)
import XCTest
import Darwin
@testable import AdbyCore

final class ManagedProcessTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    func testCapturesBytesAndExitStatus() {
        let result = CommandRunner.run("/bin/sh", ["-c", "printf hello; printf error >&2; exit 7"],
                                       environment: env, timeout: 2)
        XCTAssertEqual(result.0, 7)
        XCTAssertEqual(String(decoding: result.1, as: UTF8.self), "helloerror")
    }

    func testTimeoutEscalatesForIgnoredTERM() {
        let start = Date()
        let result = CommandRunner.run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 10"],
                                       environment: env, timeout: 0.1)
        XCTAssertEqual(result.0, CommandRunner.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    func testExitedParentCannotLeavePipeHoldingChild() {
        let start = Date()
        let result = CommandRunner.run("/bin/sh", ["-c", "trap '' TERM; /bin/sleep 10 & echo $!; exit 0"],
                                       environment: env, timeout: 0.3)
        let pid = Int32(String(decoding: result.1, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        defer { if let pid, kill(pid, 0) == 0 { kill(pid, SIGKILL) } }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        if let pid {
            // A reparented zombie may briefly await launchd; it must not be running.
            let check = CommandRunner.run("/bin/ps", ["-p", "\(pid)", "-o", "stat="], environment: env, timeout: 2)
            XCTAssertTrue(check.1.isEmpty || String(decoding: check.1, as: UTF8.self).contains("Z"))
        } else { XCTFail("Fixture must publish its child PID") }
    }

    func testCancellationAndOutputBudget() {
        let token = CommandCancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { token.cancel() }
        let start = Date()
        let result = CommandRunner.run("/bin/sleep", ["10"], environment: env, timeout: 10, cancellation: token)
        XCTAssertEqual(result.0, CommandRunner.cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        let output = CommandRunner.run("/usr/bin/yes", ["synthetic"], environment: env, timeout: 3, maxOutputBytes: 1_024)
        XCTAssertEqual(output.0, CommandRunner.outputLimitExceeded)
        XCTAssertLessThanOrEqual(output.1.count, 1_024)
        XCTAssertEqual(CommandRunner.run("/bin/echo", ["not launched"], environment: env, timeout: 1,
                                         cancellation: token).0, CommandRunner.cancelled)
    }

    func testShutdownReapsChildrenAndRejectsLateStarts() throws {
        let supervisor = ProcessSupervisor()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["10"]
        try supervisor.start(process)
        XCTAssertEqual(getpgid(process.processIdentifier), process.processIdentifier)
        supervisor.shutdown()
        supervisor.shutdown()
        XCTAssertFalse(process.isRunning)
        XCTAssertEqual(kill(process.processIdentifier, 0), -1)
        let late = Process()
        late.executableURL = URL(fileURLWithPath: "/bin/echo")
        XCTAssertThrowsError(try supervisor.start(late))
    }

    func testSingleInstanceLockReleasesWithoutDeletingTheFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("instance.lock")
        var owner: SingleInstanceLock? = SingleInstanceLock()
        XCTAssertNil(try owner?.acquire(at: url))
        let second = SingleInstanceLock()
        XCTAssertEqual(try second.acquire(at: url), getpid())
        owner = nil
        XCTAssertNil(try second.acquire(at: url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testSeparateSupervisorsDoNotStopEachOthersChildren() throws {
        let first = ProcessSupervisor(), second = ProcessSupervisor()
        let a = Process(), b = Process()
        for p in [a, b] {
            p.executableURL = URL(fileURLWithPath: "/bin/sleep")
            p.arguments = ["10"]
        }
        defer { first.shutdown(); second.shutdown() }
        try first.start(a)
        try second.start(b)
        first.shutdown()
        XCTAssertFalse(a.isRunning)
        XCTAssertTrue(b.isRunning)
    }
}
#endif
