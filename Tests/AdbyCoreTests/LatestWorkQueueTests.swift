#if os(macOS)
import XCTest
@testable import AdbyCore

final class LatestWorkQueueTests: XCTestCase {
    private final class Records: @unchecked Sendable {
        let lock = NSLock()
        var active = 0
        var peak = 0
        var requests: [Int] = []
        var firstExit: Int32?
        func enter(_ id: Int) {
            lock.lock(); defer { lock.unlock() }
            active += 1; peak = max(peak, active); requests.append(id)
        }
        func leave(_ code: Int32? = nil) {
            lock.lock(); defer { lock.unlock() }
            active -= 1
            if let code { firstExit = code }
        }
    }

    func testReplacementCancelsRunningCommandAndDebouncesBurst() async {
        let queue = LatestWorkQueue()
        let records = Records()
        let started = expectation(description: "First request started")
        let stopped = expectation(description: "Old command stopped")
        let latest = expectation(description: "Latest request finished")
        queue.submit(delay: 0) { token in
            records.enter(0)
            started.fulfill()
            let result = CommandRunner.run("/bin/sleep", ["10"], environment: ProcessInfo.processInfo.environment,
                                           timeout: 10, cancellation: token)
            records.leave(result.0)
            stopped.fulfill()
        }
        await fulfillment(of: [started], timeout: 2)
        for n in 1...100 {
            queue.submit { _ in
                records.enter(n)
                records.leave()
                if n == 100 { latest.fulfill() }
            }
        }
        await fulfillment(of: [stopped, latest], timeout: 3)
        XCTAssertEqual(records.peak, 1)
        XCTAssertEqual(records.requests, [0, 100])
        XCTAssertEqual(records.firstExit, CommandRunner.cancelled)
    }

    func testCancelPreventsDelayedLaunch() async {
        let queue = LatestWorkQueue()
        let ran = expectation(description: "Cancelled work must not run")
        ran.isInverted = true
        queue.submit { _ in ran.fulfill() }
        queue.cancel()
        await fulfillment(of: [ran], timeout: 0.3)
    }
}
#endif
