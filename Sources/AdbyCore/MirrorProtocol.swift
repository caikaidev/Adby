import Foundation

/// scrcpy 4.1 wire protocol: the video stream framing and the client → device
/// control messages. Layouts follow `app/src/demuxer.c` and
/// `app/tests/test_control_msg_serialize.c` at the v4.1 tag.
public enum MirrorProtocol {
    public static let codecH264: UInt32 = 0x6832_3634
    public static let deviceNameLength = 64
    public static let headerSize = 12

    public enum Packet: Equatable {
        case session(width: Int, height: Int)
        case config(Data)
        case frame(Data, key: Bool, pts: UInt64)
    }

    public struct ProtocolError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    /// Incremental video-socket parser. Feed bytes in arbitrary chunks after
    /// the dummy byte and device name; packets are returned once complete.
    public struct Demuxer {
        public private(set) var codecID: UInt32?
        private var buffer = Data()
        /// Large I-frames are well under this; anything bigger means a desynced stream.
        public static let maxPacketSize = 32 << 20

        public init() {}

        public mutating func feed(_ chunk: Data) throws -> [Packet] {
            buffer.append(chunk)
            var packets: [Packet] = []
            var offset = buffer.startIndex
            defer { buffer.removeSubrange(buffer.startIndex..<offset); buffer = Data(buffer) }
            if codecID == nil {
                guard buffer.endIndex - offset >= 4 else { return packets }
                let id = Self.read32(buffer, offset)
                offset += 4
                codecID = id
                guard id == MirrorProtocol.codecH264 else {
                    throw ProtocolError(description: id == 0 ? "video disabled by the device"
                                        : String(format: "unsupported codec id 0x%08x", id))
                }
            }
            while buffer.endIndex - offset >= MirrorProtocol.headerSize {
                if buffer[offset] & 0x80 != 0 {
                    let width = Int(Self.read32(buffer, offset + 4)), height = Int(Self.read32(buffer, offset + 8))
                    guard width > 0, height > 0 else { throw ProtocolError(description: "invalid session size \(width)x\(height)") }
                    packets.append(.session(width: width, height: height))
                    offset += MirrorProtocol.headerSize
                    continue
                }
                let flags = Self.read64(buffer, offset)
                let length = Int(Self.read32(buffer, offset + 8))
                guard length > 0, length <= Self.maxPacketSize else {
                    throw ProtocolError(description: "invalid packet size \(length)")
                }
                let start = offset + MirrorProtocol.headerSize
                guard buffer.endIndex - start >= length else { break }
                let payload = Data(buffer[start..<start + length])
                offset = start + length
                if flags & (1 << 62) != 0 {
                    packets.append(.config(payload))
                } else {
                    packets.append(.frame(payload, key: flags & (1 << 61) != 0, pts: flags & ((1 << 61) - 1)))
                }
            }
            return packets
        }

        static func read32(_ d: Data, _ i: Int) -> UInt32 {
            (UInt32(d[i]) << 24) | (UInt32(d[i + 1]) << 16) | (UInt32(d[i + 2]) << 8) | UInt32(d[i + 3])
        }
        static func read64(_ d: Data, _ i: Int) -> UInt64 {
            (UInt64(read32(d, i)) << 32) | UInt64(read32(d, i + 4))
        }
    }

    /// The 64-byte, NUL-padded device name sent after the dummy byte.
    public static func deviceName(_ field: Data) -> String {
        let bytes = field.prefix(deviceNameLength).prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Control messages

    public enum MessageType: UInt8 {
        case injectKeycode = 0, injectText, injectTouchEvent, injectScrollEvent, backOrScreenOn
        case setClipboard = 9
        case resetVideo = 17
    }

    public enum KeyAction: UInt8 { case down = 0, up = 1 }
    public enum TouchAction: UInt8 { case down = 0, up = 1, move = 2 }

    /// `AMOTION_EVENT_BUTTON_PRIMARY`.
    public static let primaryButton: UInt32 = 1
    /// scrcpy's pointer id for a mouse (`SC_POINTER_ID_MOUSE`, -1 as u64).
    public static let mousePointerID: UInt64 = .max
    public static let injectTextMaxLength = 300
    public static let clipboardTextMaxLength = (1 << 18) - 14

    public struct Position: Equatable {
        public var x: Int32, y: Int32
        public var width: UInt16, height: UInt16
        public init(x: Int32, y: Int32, width: UInt16, height: UInt16) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    public static func injectKeycode(action: KeyAction, keycode: UInt32, repeat count: UInt32 = 0, metaState: UInt32 = 0) -> Data {
        var d = Data([MessageType.injectKeycode.rawValue, action.rawValue])
        append32(&d, keycode); append32(&d, count); append32(&d, metaState)
        return d
    }

    /// Truncated at `injectTextMaxLength` UTF-8 bytes without splitting a character.
    /// The server types each character through the virtual keyboard map, so only
    /// text that `canInjectAsText` accepts arrives intact.
    public static func injectText(_ text: String) -> Data {
        let bytes = utf8(text, limit: injectTextMaxLength)
        var d = Data([MessageType.injectText.rawValue])
        append32(&d, UInt32(bytes.count))
        d.append(contentsOf: bytes)
        return d
    }

    /// Sets the device clipboard; with `paste` the server then injects PASTE.
    /// Sequence 0 asks for no acknowledgement.
    public static func setClipboard(_ text: String, paste: Bool, sequence: UInt64 = 0) -> Data {
        let bytes = utf8(text, limit: clipboardTextMaxLength)
        var d = Data([MessageType.setClipboard.rawValue])
        append64(&d, sequence)
        d.append(paste ? 1 : 0)
        append32(&d, UInt32(bytes.count))
        d.append(contentsOf: bytes)
        return d
    }

    /// The server's virtual keyboard map has no entries for CJK, emoji or most
    /// accented letters ("Could not inject char"), so only ASCII is typed directly.
    public static func canInjectAsText(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(\.isASCII)
    }

    private static func utf8(_ text: String, limit: Int) -> [UInt8] {
        var bytes = Array(text.utf8)
        if bytes.count > limit {
            var end = limit
            while end > 0 && bytes[end] & 0xC0 == 0x80 { end -= 1 }
            bytes = Array(bytes[..<end])
        }
        return bytes
    }

    public static func injectTouch(action: TouchAction, pointerID: UInt64 = mousePointerID, position: Position,
                                   pressure: Float, actionButton: UInt32 = primaryButton, buttons: UInt32) -> Data {
        var d = Data([MessageType.injectTouchEvent.rawValue, action.rawValue])
        append64(&d, pointerID)
        appendPosition(&d, position)
        append16(&d, floatToU16FP(pressure))
        append32(&d, actionButton); append32(&d, buttons)
        return d
    }

    /// Scroll amounts are in [-16, 16]; positive `vertical` scrolls content up (wheel away from the user).
    public static func injectScroll(position: Position, horizontal: Float, vertical: Float, buttons: UInt32 = 0) -> Data {
        var d = Data([MessageType.injectScrollEvent.rawValue])
        appendPosition(&d, position)
        append16(&d, UInt16(bitPattern: floatToI16FP(min(max(horizontal / 16, -1), 1))))
        append16(&d, UInt16(bitPattern: floatToI16FP(min(max(vertical / 16, -1), 1))))
        append32(&d, buttons)
        return d
    }

    public static func backOrScreenOn(action: KeyAction) -> Data {
        Data([MessageType.backOrScreenOn.rawValue, action.rawValue])
    }

    /// Asks the encoder for a new key frame, e.g. after the decoder had to be flushed.
    public static func resetVideo() -> Data { Data([MessageType.resetVideo.rawValue]) }

    static func floatToU16FP(_ f: Float) -> UInt16 {
        let u = UInt32(min(max(f, 0), 1) * 65_536)
        return UInt16(min(u, 0xFFFF))
    }

    static func floatToI16FP(_ f: Float) -> Int16 {
        let i = Int32(min(max(f, -1), 1) * 32_768)
        return Int16(min(i, 0x7FFF))
    }

    private static func appendPosition(_ d: inout Data, _ p: Position) {
        append32(&d, UInt32(bitPattern: p.x)); append32(&d, UInt32(bitPattern: p.y))
        append16(&d, p.width); append16(&d, p.height)
    }
    private static func append16(_ d: inout Data, _ v: UInt16) { d.append(UInt8(v >> 8)); d.append(UInt8(v & 0xFF)) }
    private static func append32(_ d: inout Data, _ v: UInt32) { append16(&d, UInt16(v >> 16)); append16(&d, UInt16(v & 0xFFFF)) }
    private static func append64(_ d: inout Data, _ v: UInt64) { append32(&d, UInt32(v >> 32)); append32(&d, UInt32(v & 0xFFFF_FFFF)) }

    // MARK: H.264 Annex B → AVCC

    /// NAL units of an Annex B byte stream, without start codes.
    public static func nalUnits(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var starts: [(start: Int, codeLength: Int)] = []
        var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0 {
                if bytes[i + 2] == 1 { starts.append((i, 3)); i += 3; continue }
                if i + 3 < bytes.count, bytes[i + 2] == 0, bytes[i + 3] == 1 { starts.append((i, 4)); i += 4; continue }
            }
            i += 1
        }
        guard !starts.isEmpty else { return bytes.isEmpty ? [] : [data] }
        var units: [Data] = []
        for (n, s) in starts.enumerated() {
            let begin = s.start + s.codeLength
            let end = n + 1 < starts.count ? starts[n + 1].start : bytes.count
            if end > begin { units.append(Data(bytes[begin..<end])) }
        }
        return units
    }

    /// 4-byte big-endian length prefixes, as `CMSampleBuffer` expects.
    public static func avcc(_ annexB: Data) -> Data {
        var out = Data()
        for unit in nalUnits(annexB) {
            append32(&out, UInt32(unit.count))
            out.append(unit)
        }
        return out
    }

    /// SPS (type 7) and PPS (type 8) from a config packet.
    public static func parameterSets(_ config: Data) -> (sps: Data, pps: Data)? {
        let units = nalUnits(config)
        guard let sps = units.first(where: { ($0.first ?? 0) & 0x1F == 7 }),
              let pps = units.first(where: { ($0.first ?? 0) & 0x1F == 8 }) else { return nil }
        return (sps, pps)
    }
}

/// Maps the mirror view (points, top-left origin) to the decoded video frame,
/// which `max_size` may have scaled down.
public struct MirrorGeometry: Equatable {
    public var viewSize: CGSize
    public var videoSize: CGSize

    public init(viewSize: CGSize, videoSize: CGSize) {
        self.viewSize = viewSize; self.videoSize = videoSize
    }

    /// Aspect-fit rectangle of the video inside the view; the rest is letterbox.
    public var contentRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0, viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let scale = min(viewSize.width / videoSize.width, viewSize.height / videoSize.height)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        return CGRect(x: (viewSize.width - size.width) / 2, y: (viewSize.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Video-frame coordinates for a view point; nil in the letterbox unless `clamped`.
    public func videoPoint(forView p: CGPoint, clamped: Bool = false) -> CGPoint? {
        let rect = contentRect
        guard rect.width > 0 else { return nil }
        var q = p
        if clamped {
            q.x = min(max(q.x, rect.minX), rect.maxX - 0.001)
            q.y = min(max(q.y, rect.minY), rect.maxY - 0.001)
        } else if !(rect.minX..<rect.maxX).contains(q.x) || !(rect.minY..<rect.maxY).contains(q.y) {
            return nil
        }
        let x = (q.x - rect.minX) / rect.width * videoSize.width
        let y = (q.y - rect.minY) / rect.height * videoSize.height
        return CGPoint(x: min(x.rounded(.down), videoSize.width - 1), y: min(y.rounded(.down), videoSize.height - 1))
    }

    /// Control-message position: scrcpy expects video-frame coordinates and
    /// drops events whose frame size no longer matches (e.g. mid-rotation).
    public func position(forView p: CGPoint, clamped: Bool = false) -> MirrorProtocol.Position? {
        guard let v = videoPoint(forView: p, clamped: clamped) else { return nil }
        return MirrorProtocol.Position(x: Int32(v.x), y: Int32(v.y),
                                       width: UInt16(clamping: Int(videoSize.width)),
                                       height: UInt16(clamping: Int(videoSize.height)))
    }
}
