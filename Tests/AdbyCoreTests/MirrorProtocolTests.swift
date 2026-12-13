import CryptoKit
import XCTest
@testable import AdbyCore

final class MirrorProtocolTests: XCTestCase {
    private func header(config: Bool = false, key: Bool = false, pts: UInt64 = 0, size: Int) -> Data {
        var flags = pts
        if config { flags |= 1 << 62 }
        if key { flags |= 1 << 61 }
        var d = Data((0..<8).map { UInt8(truncatingIfNeeded: flags >> (56 - 8 * $0)) })
        d.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: UInt32(size) >> (24 - 8 * $0)) })
        return d
    }

    private func session(_ w: UInt32, _ h: UInt32) -> Data {
        Data([0x80, 0, 0, 0]) + Data((0..<4).map { UInt8(truncatingIfNeeded: w >> (24 - 8 * $0)) })
            + Data((0..<4).map { UInt8(truncatingIfNeeded: h >> (24 - 8 * $0)) })
    }

    private var stream: Data {
        var d = Data([0x68, 0x32, 0x36, 0x34]) // "h264"
        d += session(1080, 2340)
        let config = Data([0, 0, 0, 1, 0x67, 0x42, 0, 0, 0, 1, 0x68, 0xCE])
        d += header(config: true, size: config.count) + config
        let frame = Data([0, 0, 0, 1, 0x65, 0xAA, 0xBB])
        d += header(key: true, pts: 123_456, size: frame.count) + frame
        d += session(2340, 1080)
        let delta = Data([0, 0, 1, 0x41, 0x01])
        d += header(pts: 200_000, size: delta.count) + delta
        return d
    }

    private var expected: [MirrorProtocol.Packet] {
        [.session(width: 1080, height: 2340),
         .config(Data([0, 0, 0, 1, 0x67, 0x42, 0, 0, 0, 1, 0x68, 0xCE])),
         .frame(Data([0, 0, 0, 1, 0x65, 0xAA, 0xBB]), key: true, pts: 123_456),
         .session(width: 2340, height: 1080),
         .frame(Data([0, 0, 1, 0x41, 0x01]), key: false, pts: 200_000)]
    }

    func testDemuxerWholeStream() throws {
        var demuxer = MirrorProtocol.Demuxer()
        XCTAssertEqual(try demuxer.feed(stream), expected)
        XCTAssertEqual(demuxer.codecID, MirrorProtocol.codecH264)
    }

    func testDemuxerArbitraryChunks() throws {
        for chunkSize in [1, 2, 3, 5, 7, 11, 13, 64] {
            var demuxer = MirrorProtocol.Demuxer()
            var packets: [MirrorProtocol.Packet] = []
            var i = 0
            let data = stream
            while i < data.count {
                packets += try demuxer.feed(data.subdata(in: i..<min(i + chunkSize, data.count)))
                i += chunkSize
            }
            XCTAssertEqual(packets, expected, "chunk \(chunkSize)")
        }
    }

    func testDemuxerKeepsPartialPacket() throws {
        var demuxer = MirrorProtocol.Demuxer()
        let data = stream
        let cut = data.count - 2
        XCTAssertEqual(try demuxer.feed(data.prefix(cut)), Array(expected.dropLast()))
        XCTAssertEqual(try demuxer.feed(data.suffix(2)), [expected.last!])
    }

    func testDemuxerRejectsOtherCodecsAndBadSizes() {
        var a = MirrorProtocol.Demuxer()
        XCTAssertThrowsError(try a.feed(Data([0x68, 0x32, 0x36, 0x35])))
        var b = MirrorProtocol.Demuxer()
        XCTAssertThrowsError(try b.feed(Data([0, 0, 0, 0])))
        var c = MirrorProtocol.Demuxer()
        XCTAssertThrowsError(try c.feed(Data([0x68, 0x32, 0x36, 0x34]) + session(0, 100)))
        var d = MirrorProtocol.Demuxer()
        XCTAssertThrowsError(try d.feed(Data([0x68, 0x32, 0x36, 0x34]) + header(size: 0)))
    }

    func testDeviceName() {
        var field = Data("SM-A0000".utf8)
        field.append(Data(count: 64 - field.count))
        XCTAssertEqual(MirrorProtocol.deviceName(field), "SM-A0000")
    }

    // Byte vectors from app/tests/test_control_msg_serialize.c at scrcpy v4.1.

    func testSerializeInjectKeycode() {
        XCTAssertEqual([UInt8](MirrorProtocol.injectKeycode(action: .up, keycode: 66, repeat: 5, metaState: 0x41)),
                       [0x00, 0x01, 0x00, 0x00, 0x00, 0x42, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x41])
    }

    func testSerializeInjectText() {
        XCTAssertEqual([UInt8](MirrorProtocol.injectText("hello, world!")),
                       [0x01, 0x00, 0x00, 0x00, 0x0d] + Array("hello, world!".utf8))
    }

    func testSetClipboardMatchesScrcpy() {
        XCTAssertEqual([UInt8](MirrorProtocol.setClipboard("hello, world!", paste: true, sequence: 0x0102_0304_0506_0708)),
                       [0x09, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x01, 0x00, 0x00, 0x00, 0x0d]
                       + Array("hello, world!".utf8))
    }

    func testSetClipboardTruncatesWithoutSplittingCharacters() {
        let data = MirrorProtocol.setClipboard(String(repeating: "你", count: 100_000), paste: false)
        let length = Int(data[10]) << 24 | Int(data[11]) << 16 | Int(data[12]) << 8 | Int(data[13])
        XCTAssertLessThanOrEqual(length, MirrorProtocol.clipboardTextMaxLength)
        XCTAssertEqual(length % 3, 0)
        XCTAssertEqual(data.count, 14 + length)
        XCTAssertEqual(data[9], 0)
        XCTAssertNotNil(String(data: data.suffix(from: 14), encoding: .utf8))
    }

    func testOnlyASCIIIsInjectedAsText() {
        XCTAssertTrue(MirrorProtocol.canInjectAsText("wifi 123 ,.!"))
        XCTAssertFalse(MirrorProtocol.canInjectAsText("你好"))
        XCTAssertFalse(MirrorProtocol.canInjectAsText("café"))
        XCTAssertFalse(MirrorProtocol.canInjectAsText("👍"))
    }

    func testSerializeInjectTextLong() {
        let data = MirrorProtocol.injectText(String(repeating: "a", count: 301))
        XCTAssertEqual(data.count, 5 + 300)
        XCTAssertEqual([UInt8](data.prefix(5)), [0x01, 0x00, 0x00, 0x01, 0x2c])
        // Never splits a multi-byte character: 100 × 3-byte "中" is 300 bytes, one more is dropped whole.
        let chinese = MirrorProtocol.injectText(String(repeating: "中", count: 101))
        XCTAssertEqual(chinese.count, 5 + 300)
        XCTAssertEqual(String(decoding: chinese.dropFirst(5), as: UTF8.self), String(repeating: "中", count: 100))
        let odd = MirrorProtocol.injectText("a" + String(repeating: "中", count: 100))
        XCTAssertEqual(odd.count, 5 + 298)
    }

    func testSerializeInjectTouchEvent() {
        let data = MirrorProtocol.injectTouch(action: .down, pointerID: 0x1234567887654321,
                                              position: .init(x: 100, y: 200, width: 1080, height: 1920),
                                              pressure: 1, actionButton: 1, buttons: 1)
        XCTAssertEqual([UInt8](data), [
            0x02, 0x00,
            0x12, 0x34, 0x56, 0x78, 0x87, 0x65, 0x43, 0x21,
            0x00, 0x00, 0x00, 0x64, 0x00, 0x00, 0x00, 0xc8,
            0x04, 0x38, 0x07, 0x80,
            0xff, 0xff,
            0x00, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x01])
    }

    func testSerializeInjectScrollEvent() {
        let data = MirrorProtocol.injectScroll(position: .init(x: 260, y: 1026, width: 1080, height: 1920),
                                               horizontal: 16, vertical: -16, buttons: 1)
        XCTAssertEqual([UInt8](data), [
            0x03,
            0x00, 0x00, 0x01, 0x04, 0x00, 0x00, 0x04, 0x02,
            0x04, 0x38, 0x07, 0x80,
            0x7F, 0xFF,
            0x80, 0x00,
            0x00, 0x00, 0x00, 0x01])
        let clamped = MirrorProtocol.injectScroll(position: .init(x: 0, y: 0, width: 1, height: 1), horizontal: 40, vertical: 0)
        XCTAssertEqual([UInt8](clamped[13..<17]), [0x7F, 0xFF, 0x00, 0x00])
    }

    func testSerializeBackOrScreenOn() {
        XCTAssertEqual([UInt8](MirrorProtocol.backOrScreenOn(action: .up)), [0x04, 0x01])
    }

    func testSerializeResetVideo() {
        XCTAssertEqual([UInt8](MirrorProtocol.resetVideo()), [17])
    }

    func testMouseReleaseHasNoPressure() {
        let up = MirrorProtocol.injectTouch(action: .up, position: .init(x: 1, y: 2, width: 3, height: 4), pressure: 0, buttons: 0)
        XCTAssertEqual([UInt8](up[2..<10]), Array(repeating: 0xFF, count: 8))
        XCTAssertEqual([UInt8](up[22..<24]), [0, 0])
    }

    func testAnnexBToAVCCAndParameterSets() {
        let config = Data([0, 0, 0, 1, 0x67, 0x42, 0x00, 0x1F, 0, 0, 1, 0x68, 0xCE, 0x3C])
        let sets = MirrorProtocol.parameterSets(config)
        XCTAssertEqual(sets?.sps, Data([0x67, 0x42, 0x00, 0x1F]))
        XCTAssertEqual(sets?.pps, Data([0x68, 0xCE, 0x3C]))
        XCTAssertNil(MirrorProtocol.parameterSets(Data([0, 0, 0, 1, 0x67, 0x42])))
        let frame = Data([0, 0, 0, 1, 0x06, 0x05, 0, 0, 1, 0x65, 0x88, 0x84])
        XCTAssertEqual([UInt8](MirrorProtocol.avcc(frame)), [0, 0, 0, 2, 0x06, 0x05, 0, 0, 0, 3, 0x65, 0x88, 0x84])
    }
}

final class MirrorGeometryTests: XCTestCase {
    func testScaledVideoWithHorizontalLetterbox() {
        // 1080×2340 phone mirrored at max_size 1280 → 590×1280 video, in a 400×700 view.
        let g = MirrorGeometry(viewSize: CGSize(width: 400, height: 700), videoSize: CGSize(width: 590, height: 1280))
        let rect = g.contentRect
        XCTAssertEqual(rect.height, 700, accuracy: 0.001)
        XCTAssertEqual(rect.width, 590 * 700 / 1280, accuracy: 0.001)
        XCTAssertEqual(rect.midX, 200, accuracy: 0.001)
        XCTAssertNil(g.videoPoint(forView: CGPoint(x: 10, y: 350)), "letterbox")
        let center = g.videoPoint(forView: CGPoint(x: 200, y: 350))!
        XCTAssertEqual(center, CGPoint(x: 295, y: 640))
        XCTAssertEqual(g.position(forView: CGPoint(x: 200, y: 350)),
                       MirrorProtocol.Position(x: 295, y: 640, width: 590, height: 1280))
        let corner = g.videoPoint(forView: CGPoint(x: rect.maxX + 50, y: rect.maxY + 50), clamped: true)!
        XCTAssertEqual(corner, CGPoint(x: 589, y: 1279))
        let origin = g.videoPoint(forView: CGPoint(x: -5, y: -5), clamped: true)!
        XCTAssertEqual(origin, .zero)
    }

    func testVerticalLetterboxAfterRotation() {
        // Landscape video in a tall pane: bars above and below.
        let g = MirrorGeometry(viewSize: CGSize(width: 400, height: 700), videoSize: CGSize(width: 1280, height: 590))
        let rect = g.contentRect
        XCTAssertEqual(rect.width, 400, accuracy: 0.001)
        XCTAssertEqual(rect.minY, (700 - 590 * 400 / 1280) / 2, accuracy: 0.001)
        XCTAssertNil(g.videoPoint(forView: CGPoint(x: 200, y: 5)))
        let p = g.videoPoint(forView: CGPoint(x: 400 - 0.0001, y: rect.maxY - 0.0001))!
        XCTAssertEqual(p, CGPoint(x: 1279, y: 589))
        XCTAssertEqual(g.videoPoint(forView: CGPoint(x: 200, y: 350)), CGPoint(x: 640, y: 295))
    }

    func testEmptySizesNeverMap() {
        XCTAssertNil(MirrorGeometry(viewSize: .zero, videoSize: CGSize(width: 10, height: 10)).videoPoint(forView: .zero))
        XCTAssertNil(MirrorGeometry(viewSize: CGSize(width: 10, height: 10), videoSize: .zero).position(forView: .zero, clamped: true))
    }
}

final class ScrcpyServerTests: XCTestCase {
    func testBundledServerMatchesPinnedHash() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Adby/Resources/scrcpy/scrcpy-server")
        let data = try Data(contentsOf: url)
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, ScrcpyServer.sha256)
        XCTAssertEqual(ScrcpyServer.version, "4.1")
        for name in ["LICENSE", "NOTICE"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent(name).path))
        }
    }

    func testServerArguments() {
        XCTAssertEqual(ScrcpyServer.socketName(scid: 0x1234abcd), "scrcpy_1234abcd")
        XCTAssertEqual(ScrcpyServer.socketName(scid: 0xab), "scrcpy_000000ab")
        let args = ScrcpyServer.shellArguments(scid: 0xab, maxSize: 1280, maxFPS: 60)
        XCTAssertEqual(Array(args.prefix(6)), ["CLASSPATH=/data/local/tmp/adby-scrcpy-server-4.1.jar", "app_process", "/",
                                               "com.genymobile.scrcpy.Server", "4.1", "scid=000000ab"])
        XCTAssertTrue(args.contains("tunnel_forward=true"))
        XCTAssertTrue(args.contains("audio=false"))
        XCTAssertTrue(args.contains("max_size=1280"))
        XCTAssertTrue((1...0x7FFF_FFFF).contains(ScrcpyServer.randomSCID()))
    }
}
