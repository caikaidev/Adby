import AppKit
import AdbyCore

/// Coarse full-frame comparison used to tell whether the page moved while the
/// layout was being read. Small cursor/clock changes stay below the threshold.
struct ScreenshotMotionDetector {
    static func changed(from: Data, to: Data, region: PageInspection.Rect? = nil) -> Bool? {
        guard let before = NSBitmapImageRep(data: from), let after = NSBitmapImageRep(data: to),
              before.pixelsWide == after.pixelsWide, before.pixelsHigh == after.pixelsHigh,
              !before.isPlanar, !after.isPlanar, before.bitsPerSample == 8, after.bitsPerSample == 8,
              before.samplesPerPixel >= 3, after.samplesPerPixel >= 3,
              let a = before.bitmapData, let b = after.bitmapData else { return nil }
        let width = before.pixelsWide, height = before.pixelsHigh
        let area = region ?? PageInspection.Rect(x: 0, y: 0, width: width, height: height)
        // Status-bar clocks and navigation hints are noisy and unrelated to layout.
        let topInset = min(120, height / 8)
        let bottomInset = min(40, height / 20)
        let x0 = max(0, area.x), x1 = min(width, area.maxX)
        let y0 = max(area.y, topInset), y1 = min(area.maxY, height - bottomInset)
        guard x1 > x0, y1 > y0 else { return nil }

        let aRow = before.bytesPerRow, bRow = after.bytesPerRow
        let aStep = before.samplesPerPixel, bStep = after.samplesPerPixel
        var total = 0, changed = 0
        var y = y0
        while y < y1 {
            var x = x0
            while x < x1 {
                let ai = y * aRow + x * aStep
                let bi = y * bRow + x * bStep
                var difference = 0
                for c in 0..<3 {
                    difference = max(difference, abs(Int(a[ai + c]) - Int(b[bi + c])))
                }
                if difference > 12 { changed += 1 }
                total += 1
                x += 3
            }
            y += 3
        }
        guard total >= 100 else { return nil }
        return changed > max(20, total / 400)
    }
}
