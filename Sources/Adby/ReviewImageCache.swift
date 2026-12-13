#if os(macOS)
import AppKit

/// A deterministic byte budget, unlike NSCache's advisory totalCostLimit.
@MainActor
final class ReviewImageCache {
    private struct Entry {
        let image: NSImage
        let bytes: Int
    }
    let byteLimit: Int
    private var entries: [String: Entry] = [:]
    private var recency: [String] = []
    private(set) var byteCount = 0
    var count: Int { entries.count }

    init(byteLimit: Int = 32 * 1_024 * 1_024) { self.byteLimit = max(0, byteLimit) }

    subscript(key: String) -> NSImage? {
        get {
            guard let entry = entries[key] else { return nil }
            recency.removeAll { $0 == key }
            recency.append(key)
            return entry.image
        }
        set {
            if let old = entries.removeValue(forKey: key) { byteCount -= old.bytes }
            recency.removeAll { $0 == key }
            guard let image = newValue,
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let bytes = cg.bytesPerRow * cg.height
            guard bytes <= byteLimit else { return }
            while byteCount + bytes > byteLimit, let oldest = recency.first {
                recency.removeFirst()
                if let old = entries.removeValue(forKey: oldest) { byteCount -= old.bytes }
            }
            entries[key] = Entry(image: image, bytes: bytes)
            recency.append(key)
            byteCount += bytes
        }
    }

    func removeAll() {
        entries.removeAll()
        recency.removeAll()
        byteCount = 0
    }
}
#endif
