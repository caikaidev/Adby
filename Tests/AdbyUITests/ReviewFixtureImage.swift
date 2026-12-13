#if os(macOS)
import AppKit
import XCTest

/// Keep fixture pixels, not platform-synthesized text or EXIF metadata.
func reviewFixturePNG(_ bitmap: NSBitmapImageRep) throws -> Data {
    let encoded = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    var png = Data(encoded.prefix(8))
    var offset = 8
    while offset + 12 <= encoded.count {
        let length = encoded[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
        let end = offset + length + 12
        guard end <= encoded.count else { throw CocoaError(.fileReadCorruptFile) }
        let kind = String(decoding: encoded[offset + 4..<offset + 8], as: UTF8.self)
        if !["tEXt", "zTXt", "iTXt", "eXIf"].contains(kind) { png.append(encoded[offset..<end]) }
        offset = end
    }
    return png
}
#endif
