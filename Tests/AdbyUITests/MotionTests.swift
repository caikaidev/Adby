#if os(macOS)
import SwiftUI
import XCTest
@testable import Adby

@MainActor
final class MotionTests: XCTestCase {
    func testTokensAreOrderedAndStable() {
        XCTAssertEqual(AdbyMotion.allCases, [.instant, .snappy, .gentle, .overlay])
        let durations = AdbyMotion.allCases.map(\.duration)
        XCTAssertEqual(durations, durations.sorted())
        XCTAssertEqual(durations, durations.sorted(by: <), "Tokens must stay distinct and ordered")
        XCTAssertEqual(Set(durations).count, durations.count, "Tokens must not collapse onto the same duration")
    }

    func testSharedMotionIsNotInstant() {
        XCTAssertEqual(AdbyMotion.instant.duration, 0.12, accuracy: 0.0001)
        XCTAssertEqual(AdbyMotion.snappy.duration, 0.15, accuracy: 0.0001)
        XCTAssertEqual(AdbyMotion.gentle.duration, 0.2, accuracy: 0.0001)
        XCTAssertEqual(AdbyMotion.overlay.duration, 0.3, accuracy: 0.0001)
    }

    func testReduceMotionDisablesAnimation() {
        for motion in AdbyMotion.allCases {
            XCTAssertNil(motion.animation(reduceMotion: true))
            XCTAssertNotNil(motion.animation(reduceMotion: false))
        }
    }

    func testWithAnimationReturnsBodyResultUnderBothSettings() {
        XCTAssertEqual(withAdbyMotion(.snappy) { 42 }, 42)
        XCTAssertEqual(withAdbyMotion(.instant) { "ok" }, "ok")
    }
}
#endif
