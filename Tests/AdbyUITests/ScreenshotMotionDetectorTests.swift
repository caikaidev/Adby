#if os(macOS)
import AppKit
import XCTest
@testable import Adby

final class ScreenshotMotionDetectorTests: XCTestCase {
    private func png(width: Int = 120, height: Int = 100,
                     fill: (Int, Int) -> (UInt8, UInt8, UInt8)) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32)!
        let data = rep.bitmapData!
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = fill(x, y)
                let i = y * rep.bytesPerRow + x * 4
                data[i] = r; data[i + 1] = g; data[i + 2] = b; data[i + 3] = 255
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    func testStableFrames() {
        let frame = png { _, _ in (240, 240, 240) }
        XCTAssertEqual(ScreenshotMotionDetector.changed(from: frame, to: frame), false)
    }

    func testLargeChangeIsDetectedButCursorBlinkIsNot() {
        let base = png { x, y in
            (20..<100).contains(x) && (30..<70).contains(y) ? (40, 40, 40) : (240, 240, 240)
        }
        let block = png { x, y in
            (30..<90).contains(x) && (35..<65).contains(y) ? (10, 10, 10)
                : ((20..<100).contains(x) && (30..<70).contains(y) ? (40, 40, 40) : (240, 240, 240))
        }
        XCTAssertEqual(ScreenshotMotionDetector.changed(from: base, to: block), true)

        let cursor = png { x, y in
            (58..<60).contains(x) && (40..<60).contains(y) ? (0, 0, 0)
                : ((20..<100).contains(x) && (30..<70).contains(y) ? (40, 40, 40) : (240, 240, 240))
        }
        XCTAssertEqual(ScreenshotMotionDetector.changed(from: base, to: cursor), false)
    }

    func testIncompatibleFramesReturnUnknown() {
        let a = png { _, _ in (255, 255, 255) }
        let b = png(width: 80, height: 80) { _, _ in (255, 255, 255) }
        XCTAssertNil(ScreenshotMotionDetector.changed(from: a, to: b))
        XCTAssertNil(ScreenshotMotionDetector.changed(from: Data(), to: a))
    }
}
#endif
