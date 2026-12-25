import Foundation

extension PageInspection {
    /// Tree bounds are already in the current screen orientation. Only the
    /// natural dimensions from wm size need rotating before scaling.
    public struct CoordinateTransform {
        public let scaleX: CGFloat
        public let scaleY: CGFloat

        public init(_ space: CoordinateSpace?) {
            func scale(_ screenshot: Int?, _ display: Int?) -> CGFloat {
                guard let screenshot, screenshot > 0, let display, display > 0 else { return 1 }
                return CGFloat(screenshot) / CGFloat(display)
            }
            scaleX = scale(space?.screenshotWidth, space?.width)
            scaleY = scale(space?.screenshotHeight, space?.height)
        }

        public func screenshotPoint(x: Int, y: Int) -> CGPoint {
            CGPoint(x: CGFloat(x) * scaleX, y: CGFloat(y) * scaleY)
        }

        public func displayPoint(x: Int, y: Int) -> (x: Int, y: Int) {
            (Int(floor(CGFloat(x) / scaleX)), Int(floor(CGFloat(y) / scaleY)))
        }

        public func screenshotRect(_ rect: Rect) -> Rect {
            Self.coveringRect(rect, scaleX: scaleX, scaleY: scaleY)
        }

        public func displayRect(_ rect: Rect) -> Rect {
            Self.coveringRect(rect, scaleX: 1 / scaleX, scaleY: 1 / scaleY)
        }

        private static func coveringRect(_ rect: Rect, scaleX: CGFloat, scaleY: CGFloat) -> Rect {
            // Snap floating-point noise at integral edges before rounding outward.
            func edge(_ value: CGFloat, _ upper: Bool) -> Int {
                let nearest = value.rounded()
                if abs(nearest - value) < 1e-8 { return Int(nearest) }
                return Int(upper ? ceil(value) : floor(value))
            }
            let x = edge(CGFloat(rect.x) * scaleX, false)
            let y = edge(CGFloat(rect.y) * scaleY, false)
            return Rect(x: x, y: y, width: edge(CGFloat(rect.maxX) * scaleX, true) - x,
                        height: edge(CGFloat(rect.maxY) * scaleY, true) - y)
        }
    }

    /// Logical metadata for the default display captured by screencap.
    public static func parseDisplayInfo(_ output: String) -> CoordinateSpace? {
        let pattern = #"(mOverrideDisplayInfo|mBaseDisplayInfo)=DisplayInfo\{[^\n]*\bdisplayId 0,.*?\breal (\d+) x (\d+),.*?\brotation ([0-3])(?:,|\s).*?\bdensity (\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let source = output as NSString
        let matches = regex.matches(in: output, range: NSRange(location: 0, length: source.length))
        let preferred = matches.first { source.substring(with: $0.range(at: 1)) == "mOverrideDisplayInfo" }
        guard let match = preferred ?? matches.first,
              let width = Int(source.substring(with: match.range(at: 2))), width > 0,
              let height = Int(source.substring(with: match.range(at: 3))), height > 0 else { return nil }
        return CoordinateSpace(displayID: 0, width: width, height: height,
                               rotation: Int(source.substring(with: match.range(at: 4))),
                               density: Int(source.substring(with: match.range(at: 5))).flatMap { $0 > 0 ? $0 : nil })
    }

    public static func captureSpace(screenshot: DisplaySize, naturalDisplay: DisplaySize?,
                                    displayInfo: CoordinateSpace?, hierarchyRotation: Int?,
                                    density: Int?, fontScale: Double?) -> CoordinateSpace {
        let rotation = hierarchyRotation ?? displayInfo?.rotation
        let natural = naturalDisplay ?? screenshot
        let swap: Bool
        if let rotation {
            swap = naturalDisplay != nil && (rotation == 1 || rotation == 3)
        } else {
            swap = (natural.width > natural.height) != (screenshot.width > screenshot.height)
        }
        // A rotation disagreement can occur during capture. Prefer the tree's
        // orientation and wm dimensions in that case.
        let info = displayInfo.flatMap { $0.rotation == rotation ? $0 : nil }
        return CoordinateSpace(displayID: info?.displayID, width: info?.width ?? (swap ? natural.height : natural.width),
                               height: info?.height ?? (swap ? natural.width : natural.height),
                               rotation: rotation, density: info?.density ?? density,
                               screenshotWidth: screenshot.width, screenshotHeight: screenshot.height, fontScale: fontScale)
    }
}
