#if os(macOS)
import AppKit
import XCTest
@testable import Adby
@testable import AdbyCore

final class ScreenshotContentBoundsTests: XCTestCase {
    private func bitmap(width: Int, height: Int, fill: (Int, Int) -> (UInt8, UInt8, UInt8)) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32)!
        let data = rep.bitmapData!
        let stride = rep.bytesPerRow
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = fill(x, y)
                let i = y * stride + x * 4
                data[i] = r; data[i + 1] = g; data[i + 2] = b; data[i + 3] = 255
            }
        }
        return rep
    }

    func testFindsContentInsideLargerAccessibilityBox() {
        let rep = bitmap(width: 120, height: 100) { x, y in
            (30..<70).contains(x) && (20..<60).contains(y) ? (0, 0, 0) : (255, 255, 255)
        }
        let estimated = ScreenshotContentBounds.estimate(
            bounds: .init(x: 10, y: 5, width: 100, height: 80), bitmap: rep,
            screenshotSize: .init(width: 120, height: 100), displaySize: .init(width: 120, height: 100))
        XCTAssertEqual(estimated, .init(x: 29, y: 19, width: 42, height: 42))
    }

    func testPNGDecodeKeepsTopLeftOrientation() throws {
        let source = bitmap(width: 120, height: 100) { x, y in
            (30..<70).contains(x) && (20..<60).contains(y) ? (0, 0, 0) : (255, 255, 255)
        }
        let png = try XCTUnwrap(source.representation(using: .png, properties: [:]))
        let decoded = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(ScreenshotContentBounds.estimate(
            bounds: .init(x: 10, y: 5, width: 100, height: 80), bitmap: decoded,
            screenshotSize: .init(width: 120, height: 100), displaySize: .init(width: 120, height: 100)),
            .init(x: 29, y: 19, width: 42, height: 42))
    }

    func testIgnoresNeighbourPixelsInsideAccessibilityBox() {
        let rep = bitmap(width: 120, height: 100) { x, y in
            ((20..<50).contains(x) && (30..<70).contains(y))
                || ((55..<90).contains(x) && (35..<60).contains(y)) ? (0, 0, 0) : (255, 255, 255)
        }
        let box = PageInspection.Rect(x: 10, y: 20, width: 70, height: 60)
        let withNeighbour = ScreenshotContentBounds.estimate(
            bounds: box, bitmap: rep, screenshotSize: .init(width: 120, height: 100),
            displaySize: .init(width: 120, height: 100))
        XCTAssertNil(withNeighbour)

        let iconOnly = ScreenshotContentBounds.estimate(
            bounds: box, bitmap: rep, screenshotSize: .init(width: 120, height: 100),
            displaySize: .init(width: 120, height: 100),
            excluding: [.init(x: 55, y: 30, width: 40, height: 40)])
        XCTAssertEqual(iconOnly, .init(x: 19, y: 29, width: 32, height: 42))
    }

    func testNeighbourExclusionsIgnoreGenericContainersButKeepText() {
        func node(_ id: Int, _ bounds: PageInspection.Rect, text: String = "", idName: String = "") -> PageInspection.Node {
            PageInspection.Node(id: id, className: "android.view.View", resourceID: idName.isEmpty ? "" : "app:id/\(idName)",
                                text: text, contentDescription: "", bounds: bounds, hidden: false, depth: 0)
        }
        let screen = node(0, .init(x: 0, y: 0, width: 1200, height: 2670))
        let row = node(1, .init(x: 60, y: 20, width: 1080, height: 80))
        let icon = node(2, .init(x: 60, y: 760, width: 144, height: 144))
        let otp = node(3, .init(x: 189, y: 796, width: 728, height: 72), text: "OTP")
        let arrow = node(4, .init(x: 996, y: 760, width: 144, height: 144))
        let nodes = [screen, row, icon, otp, arrow]
        XCTAssertEqual(ScreenshotContentBounds.exclusions(for: icon, among: nodes), [otp.bounds!],
                       "generic full-screen/row/icon leaves must not own content pixels")
        XCTAssertEqual(ScreenshotContentBounds.exclusions(for: otp, among: nodes), [])
    }

    func testIgnoresBackgroundOnlyAndFullContentBoxes() {
        let empty = bitmap(width: 100, height: 100) { _, _ in (240, 240, 240) }
        XCTAssertNil(ScreenshotContentBounds.estimate(
            bounds: .init(x: 10, y: 10, width: 60, height: 60), bitmap: empty,
            screenshotSize: .init(width: 100, height: 100), displaySize: .init(width: 100, height: 100)))

        let full = bitmap(width: 100, height: 100) { x, y in
            (20..<80).contains(x) && (20..<80).contains(y) ? (10, 10, 10) : (240, 240, 240)
        }
        XCTAssertNil(ScreenshotContentBounds.estimate(
            bounds: .init(x: 20, y: 20, width: 60, height: 60), bitmap: full,
            screenshotSize: .init(width: 100, height: 100), displaySize: .init(width: 100, height: 100)))
    }

    func testScaledTouchTargetKeepsLogicalMeasurementUnits() {
        let rep = bitmap(width: 120, height: 100) { x, y in
            (30..<50).contains(x) && (35..<55).contains(y) ? (0, 0, 0) : (255, 255, 255)
        }
        let estimate = ScreenshotContentBounds.estimate(
            bounds: .init(x: 56, y: 20, width: 48, height: 48), bitmap: rep,
            screenshotSize: .init(width: 120, height: 100), displaySize: .init(width: 240, height: 100))
        XCTAssertEqual(estimate, .init(x: 58, y: 34, width: 44, height: 22))
    }

    func testPreservesFilledCardAndLowContrastOutline() {
        let box = PageInspection.Rect(x: 20, y: 20, width: 48, height: 48)
        for inset in [0, 3] {
            let surface = PageInspection.Rect(x: 20 + inset, y: 20 + inset, width: 48 - 2 * inset, height: 48 - 2 * inset)
            let rep = bitmap(width: 100, height: 100) { x, y in
                if (34..<50).contains(x) && (38..<49).contains(y) { return (30, 30, 30) }
                return surface.contains(x: x, y: y) ? (243, 243, 243) : (255, 255, 255)
            }
            XCTAssertNil(ScreenshotContentBounds.estimate(
                bounds: box, bitmap: rep, screenshotSize: .init(width: 100, height: 100),
                displaySize: .init(width: 100, height: 100)))
        }
    }

    func testRejectsMismatchedCoordinateSpaces() {
        let rep = bitmap(width: 100, height: 100) { _, _ in (255, 255, 255) }
        XCTAssertNil(ScreenshotContentBounds.estimate(
            bounds: .init(x: 0, y: 0, width: 50, height: 50), bitmap: rep,
            screenshotSize: .init(width: 200, height: 200), displaySize: .init(width: 100, height: 100)))
    }
}
#endif
