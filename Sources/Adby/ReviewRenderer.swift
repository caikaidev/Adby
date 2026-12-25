#if os(macOS)
import AppKit
import ImageIO
import AdbyCore

/// Draws exported review images: whole pages with numbered pins, and per-annotation crops.
/// All drawing uses screenshot px with a top-left origin.
enum ReviewRenderer {
    /// Uses only file images and thread-local drawing contexts, not live SwiftUI/AppKit views.
    static func writeImages(for session: DesignReview.Session, repository: ReviewRepository, to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, page) in session.pages.enumerated() {
            try autoreleasepool {
                let url = try repository.imageURL(sessionID: session.id, file: page.screenshot)
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let shot = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    throw PageInspection.ParseErrorBox(L("Cannot find the screenshot %@ for page %@", page.screenshot, index + 1))
                }
                guard let pagePNG = pagePNG(page, screenshot: shot) else {
                    throw PageInspection.ParseErrorBox(L("Unable to render the design review screenshot"))
                }
                try pagePNG.write(to: folder.appendingPathComponent(DesignReview.pageImageName(index)))
                for annotation in page.annotations {
                    try autoreleasepool {
                        guard let png = annotationPNG(annotation, screenshot: shot) else {
                            throw PageInspection.ParseErrorBox(L("Unable to render the design review screenshot"))
                        }
                        try png.write(to: folder.appendingPathComponent(DesignReview.annotationImageName(annotation.number)))
                    }
                }
            }
        }
    }

    static func color(_ severity: DesignReview.Severity) -> NSColor {
        switch severity {
        case .blocker: return NSColor(srgbRed: 0.86, green: 0.18, blue: 0.20, alpha: 1)
        case .major: return NSColor(srgbRed: 0.95, green: 0.50, blue: 0.10, alpha: 1)
        case .minor: return NSColor(srgbRed: 0.16, green: 0.47, blue: 0.85, alpha: 1)
        }
    }

    /// Pin radius in screenshot px: 30 px on a 1080 px wide screen.
    static func pinRadius(screenWidth: Int) -> Int { max(16, screenWidth / 36) }
    static func lineWidth(screenWidth: Int) -> CGFloat { CGFloat(max(3, screenWidth / 270)) }

    static func pagePNG(_ page: DesignReview.Page, screenshot: CGImage) -> Data? {
        let w = screenshot.width, h = screenshot.height
        return render(width: w, height: h) { ctx in
            drawImage(screenshot, in: CGRect(x: 0, y: 0, width: w, height: h), ctx: ctx)
            for a in page.annotations { drawTarget(a, in: ctx, lineWidth: lineWidth(screenWidth: w)) }
            for a in page.annotations { drawPin(a, radius: pinRadius(screenWidth: w), area: CGRect(x: 0, y: 0, width: w, height: h)) }
        }
    }

    /// The annotation's crop of the screenshot with the target outlined and its pin.
    static func annotationPNG(_ a: DesignReview.Annotation, screenshot: CGImage) -> Data? {
        let crop = CGRect(x: a.crop.x, y: a.crop.y, width: a.crop.width, height: a.crop.height)
            .intersection(CGRect(x: 0, y: 0, width: screenshot.width, height: screenshot.height))
        guard !crop.isEmpty, let part = screenshot.cropping(to: crop) else { return nil }
        return render(width: part.width, height: part.height) { ctx in
            ctx.translateBy(x: -crop.minX, y: -crop.minY)
            drawImage(part, in: crop, ctx: ctx)
            drawTarget(a, in: ctx, lineWidth: lineWidth(screenWidth: screenshot.width))
            drawPin(a, radius: pinRadius(screenWidth: screenshot.width), area: crop)
        }
    }

    /// Decode only the resolution needed for an 84×64 point Retina thumbnail.
    /// Export continues to use annotationPNG and the original screenshot pixels.
    static func thumbnail(_ a: DesignReview.Annotation, url: URL,
                          pixelSize: CGSize = CGSize(width: 168, height: 128)) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let crop = CGRect(x: a.crop.x, y: a.crop.y, width: a.crop.width, height: a.crop.height)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !crop.isEmpty, pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let scale = min(1, pixelSize.width / crop.width, pixelSize.height / crop.height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(ceil(CGFloat(max(width, height)) * scale))),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let shot = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let bitmap = renderBitmap(width: max(1, Int(ceil(crop.width * scale))),
                                        height: max(1, Int(ceil(crop.height * scale))), { ctx in
                  ctx.scaleBy(x: scale, y: scale)
                  ctx.translateBy(x: -crop.minX, y: -crop.minY)
                  drawImage(shot, in: CGRect(x: 0, y: 0, width: width, height: height), ctx: ctx)
                  drawTarget(a, in: ctx, lineWidth: lineWidth(screenWidth: width))
                  drawPin(a, radius: pinRadius(screenWidth: width), area: crop)
              }) else { return nil }
        let image = NSImage(size: NSSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
        image.addRepresentation(bitmap)
        return image
    }

    private static func render(width: Int, height: Int, _ body: (CGContext) -> Void) -> Data? {
        renderBitmap(width: width, height: height, body)?.representation(using: .png, properties: [:])
    }

    private static func renderBitmap(width: Int, height: Int, _ body: (CGContext) -> Void) -> NSBitmapImageRep? {
        guard width > 0, height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let bitmapContext = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let ctx = bitmapContext.cgContext
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        // flipped: true makes AppKit text and paths draw upright in the top-left system.
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body(ctx)
        NSGraphicsContext.restoreGraphicsState()
        ctx.flush()
        return rep
    }

    /// `CGContext.draw` assumes a bottom-left origin, so the image is flipped locally.
    private static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    private static func drawTarget(_ a: DesignReview.Annotation, in ctx: CGContext, lineWidth: CGFloat) {
        let color = color(a.severity)
        ctx.saveGState()
        let b = a.target.screenshotBounds
        let rect = CGRect(x: b.x, y: b.y, width: b.width, height: b.height)
        if a.target.kind != .measure {
            ctx.setFillColor(color.withAlphaComponent(0.14).cgColor)
            ctx.fill(rect)
        }
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        if a.target.kind != .node { ctx.setLineDash(phase: 0, lengths: [lineWidth * 3, lineWidth * 2]) }
        ctx.stroke(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        ctx.setLineDash(phase: 0, lengths: [])
        let transform = PageInspection.CoordinateTransform(a.target.coordinateSpace)
        for m in a.target.measurements {
            let start = transform.screenshotPoint(x: m.x1, y: m.y1)
            let end = transform.screenshotPoint(x: m.x2, y: m.y2)
            ctx.setStrokeColor(NSColor.systemRed.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.move(to: start)
            ctx.addLine(to: end)
            let horizontal = m.y1 == m.y2
            let tick = lineWidth * 4
            for p in [start, end] {
                ctx.move(to: CGPoint(x: p.x - (horizontal ? 0 : tick), y: p.y - (horizontal ? tick : 0)))
                ctx.addLine(to: CGPoint(x: p.x + (horizontal ? 0 : tick), y: p.y + (horizontal ? tick : 0)))
            }
            ctx.strokePath()
            label("\(m.dp)dp", at: CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2),
                  size: lineWidth * 9, background: .systemRed)
        }
        ctx.restoreGState()
    }

    /// Pin at the target's top-left corner, kept inside `area`.
    private static func drawPin(_ a: DesignReview.Annotation, radius: Int, area: CGRect) {
        let p = DesignReview.pinCenter(for: a.target.screenshotBounds, radius: radius, screenWidth: Int(area.maxX), screenHeight: Int(area.maxY))
        let r = CGFloat(radius)
        let center = CGPoint(x: max(CGFloat(p.x), area.minX + r), y: max(CGFloat(p.y), area.minY + r))
        let circle = NSBezierPath(ovalIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        color(a.severity).setFill()
        circle.fill()
        NSColor.white.setStroke()
        circle.lineWidth = max(2, r / 8)
        circle.stroke()
        let text = NSAttributedString(string: "\(a.number)", attributes: [
            .font: NSFont.systemFont(ofSize: r * (a.number >= 100 ? 0.75 : 1.0), weight: .bold),
            .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        text.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }

    private static func label(_ string: String, at center: CGPoint, size: CGFloat, background: NSColor) {
        let text = NSAttributedString(string: string, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: size, weight: .bold), .foregroundColor: NSColor.white,
        ])
        let s = text.size()
        let box = CGRect(x: center.x - s.width / 2 - size * 0.3, y: center.y - s.height / 2, width: s.width + size * 0.6, height: s.height)
        background.setFill()
        NSBezierPath(roundedRect: box, xRadius: size * 0.25, yRadius: size * 0.25).fill()
        text.draw(at: CGPoint(x: box.minX + size * 0.3, y: box.minY))
    }
}
#endif
