import AppKit
import AdbyCore

/// Estimates the visible content box of an accessibility node from screenshot
/// pixels. The result is explicitly an estimate: it is never used as a layout
/// value for automatic verification.
struct ScreenshotContentBounds {
    /// Neighbour boxes whose pixels must not inflate this node's content box.
    /// Generic full-screen/row leaves are ignored: only content-bearing leaves
    /// that are not four times larger than the node can own pixels inside it.
    static func exclusions(for node: PageInspection.Node, among nodes: [PageInspection.Node]) -> [PageInspection.Rect] {
        guard let bounds = node.bounds else { return [] }
        return nodes.compactMap { other in
            guard other !== node, other.children.isEmpty, other.isVisible,
                  !other.text.isEmpty || !other.contentDescription.isEmpty || !other.idName.isEmpty
                    || !other.sourceTag.isEmpty,
                  let otherBounds = other.bounds,
                  otherBounds.maxX > bounds.x, otherBounds.x < bounds.maxX,
                  otherBounds.maxY > bounds.y, otherBounds.y < bounds.maxY,
                  otherBounds.area <= bounds.area * 4 else { return nil }
            if node.ancestry.contains(where: { $0 === other }) { return nil }
            if other.ancestry.contains(where: { $0 === node }) { return nil }
            return otherBounds
        }
    }

    static func estimate(bounds: PageInspection.Rect, bitmap: NSBitmapImageRep,
                         screenshotSize: CGSize, displaySize: CGSize,
                         excluding: [PageInspection.Rect] = []) -> PageInspection.Rect? {
        guard screenshotSize.width > 0, screenshotSize.height > 0,
              abs(screenshotSize.width - displaySize.width) < 0.5,
              abs(screenshotSize.height - displaySize.height) < 0.5,
              !bitmap.isPlanar, bitmap.bitsPerSample == 8,
              let data = bitmap.bitmapData else { return nil }
        let samples = bitmap.samplesPerPixel
        guard samples == 1 || samples == 3 || samples == 4 else { return nil }
        let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
        let bytesPerRow = bitmap.bytesPerRow
        let x0 = min(max(0, bounds.x), width), y0 = min(max(0, bounds.y), height)
        let x1 = min(max(0, bounds.maxX), width), y1 = min(max(0, bounds.maxY), height)
        let bw = x1 - x0, bh = y1 - y0
        guard bw >= 6, bh >= 6 else { return nil }

        let channels = min(3, samples)
        @inline(__always) func pixel(_ x: Int, _ y: Int, _ channel: Int) -> Int {
            Int(data[y * bytesPerRow + x * samples + channel])
        }
        @inline(__always) func key(_ x: Int, _ y: Int) -> (UInt32, [Int]) {
            var k: UInt32 = 0
            var color: [Int] = []
            for c in 0..<channels {
                let v = pixel(x, y, c)
                color.append(v)
                k = (k << 5) | UInt32(v >> 3)
            }
            return (k, color)
        }

        var counts: [UInt32: Int] = [:]
        var colors: [UInt32: [Int]] = [:]
        var samplesSeen = 0
        let step = max(1, min(bw, bh) / 40)
        @inline(__always) func record(_ x: Int, _ y: Int) {
            let (k, color) = key(x, y)
            counts[k, default: 0] += 1
            colors[k] = color
            samplesSeen += 1
        }
        var x = x0
        while x < x1 {
            record(x, y0); record(x, y1 - 1)
            x += step
        }
        var y = y0
        while y < y1 {
            record(x0, y); record(x1 - 1, y)
            y += step
        }
        guard samplesSeen >= 8,
              let mode = counts.max(by: { $0.value < $1.value }),
              mode.value * 5 >= samplesSeen,
              let background = colors[mode.key] else { return nil }

        @inline(__always) func isContent(_ x: Int, _ y: Int) -> Bool {
            var difference = 0
            for c in 0..<channels {
                difference = max(difference, abs(pixel(x, y, c) - background[c]))
            }
            return difference > 24
        }
        @inline(__always) func isExcluded(_ x: Int, _ y: Int) -> Bool {
            excluding.contains { $0.contains(x: x, y: y) }
        }

        // Sibling semantics boxes can overlap and leak a neighbour's glyph pixels
        // into this box. Components whose centroid belongs to another reported
        // node are dropped, so a 48 dp icon box does not grow into adjacent text.
        var visited = [Bool](repeating: false, count: bw * bh)
        var minX = x1, minY = y1, maxX = x0 - 1, maxY = y0 - 1
        var contentPixels = 0
        var stack: [(Int, Int)] = []
        for py in y0..<y1 {
            for px in x0..<x1 where isContent(px, py) && !visited[(py - y0) * bw + (px - x0)] {
                var count = 0, sumX = 0, sumY = 0
                var cMinX = px, cMinY = py, cMaxX = px, cMaxY = py
                stack.append((px, py))
                visited[(py - y0) * bw + (px - x0)] = true
                while let (cx, cy) = stack.popLast() {
                    count += 1; sumX += cx; sumY += cy
                    cMinX = min(cMinX, cx); cMinY = min(cMinY, cy)
                    cMaxX = max(cMaxX, cx); cMaxY = max(cMaxY, cy)
                    for (nx, ny) in [(cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1)] {
                        guard nx >= x0, nx < x1, ny >= y0, ny < y1 else { continue }
                        let index = (ny - y0) * bw + (nx - x0)
                        guard !visited[index], isContent(nx, ny) else { continue }
                        visited[index] = true
                        stack.append((nx, ny))
                    }
                }
                guard count >= 4 else { continue }
                let centerX = sumX / count, centerY = sumY / count
                guard !isExcluded(centerX, centerY) else { continue }
                minX = min(minX, cMinX); minY = min(minY, cMinY)
                maxX = max(maxX, cMaxX); maxY = max(maxY, cMaxY)
                contentPixels += count
            }
        }
        guard contentPixels >= 6, maxX >= minX, maxY >= minY else { return nil }
        let left = max(x0, minX - 1), top = max(y0, minY - 1)
        let right = min(x1, maxX + 2), bottom = min(y1, maxY + 2)
        let candidate = PageInspection.Rect(x: left, y: top, width: right - left, height: bottom - top)
        guard candidate.width >= 4, candidate.height >= 4 else { return nil }
        guard candidate.area * 100 < bounds.area * 94 else { return nil }
        return candidate
    }
}
