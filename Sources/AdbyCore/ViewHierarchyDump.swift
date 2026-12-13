import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The real View tree of a debuggable app, read over JDWP with the same DDM
/// "view-hierarchy" chunks the old Android Device Monitor used. Read-only: no
/// app change, no developer setting, no restart.
extension PageInspection {
    // MARK: ViewDebug dump

    /// Parses `ViewDebug.dump` output (DDM `VURT` op 1, properties on, V1 text):
    /// one view per line, indented by depth, `Cls@hash key=len,value …`, ending with
    /// `DONE.`. `len` counts UTF-16 units, so values may contain spaces and newlines.
    /// Screen bounds come from `getLocationOnScreen`; a view is hidden when it or any
    /// ancestor is not VISIBLE or fully transparent.
    public static func parseViewDump(_ data: Data, package: String, nextID: inout Int, isCancelled: () -> Bool = { false }) throws -> [Node] {
        if isCancelled() { throw CancellationError() }
        let u = Array(String(decoding: data, as: UTF8.self).utf16)
        let space: UInt16 = 32, newline: UInt16 = 10, equals: UInt16 = 61, comma: UInt16 = 44
        func string(_ a: Int, _ b: Int) -> String { String(decoding: u[a..<b], as: UTF16.self) }
        var roots: [Node] = []
        var stack: [Node] = []
        var i = 0
        var sawDone = false
        while i < u.count {
            if isCancelled() { throw CancellationError() }
            var depth = 0
            while i < u.count && u[i] == space { depth += 1; i += 1 }
            let headStart = i
            while i < u.count && u[i] != space && u[i] != newline { i += 1 }
            let head = string(headStart, i)
            if head == "DONE." { sawDone = true; break }
            var props: [String: String] = [:]
            while i < u.count && u[i] == space {
                if isCancelled() { throw CancellationError() }
                i += 1
                if i >= u.count || u[i] == newline { break }
                let keyStart = i
                while i < u.count && u[i] != equals && u[i] != newline { i += 1 }
                guard i < u.count, u[i] == equals else { throw ParseError(L("Malformed view tree: an attribute of %@ is missing =", head)) }
                let key = string(keyStart, i)
                i += 1
                var length = 0
                while i < u.count, u[i] >= 48 && u[i] <= 57 { length = length * 10 + Int(u[i] - 48); i += 1 }
                guard i < u.count, u[i] == comma else { throw ParseError(L("Malformed view tree: %@ is missing a length", key)) }
                i += 1
                let end = min(i + length, u.count)
                props[key] = string(i, end)
                i = end
            }
            if i < u.count && u[i] == newline { i += 1 }
            guard !head.isEmpty else { continue }

            let at = head.lastIndex(of: "@")
            let className = at.map { String(head[..<$0]) } ?? head
            let hash = at.map { String(head[head.index(after: $0)...]) } ?? ""
            while stack.count > depth { stack.removeLast() }
            let parent = stack.last
            let x = Int(props["layout:getLocationOnScreen_x()"] ?? "")
            let y = Int(props["layout:getLocationOnScreen_y()"] ?? "")
            let w = Int(props["layout:getWidth()"] ?? "")
            let h = Int(props["layout:getHeight()"] ?? "")
            let bounds = x.flatMap { x in y.flatMap { y in w.flatMap { w in h.map { Rect(x: x, y: y, width: w, height: $0) } } } }
            let visibility = props["getVisibility()"] ?? "VISIBLE"
            let transparent = Double(props["drawing:getAlpha()"] ?? "") == 0
            let hidden = (parent?.hidden ?? false) || visibility != "VISIBLE" || transparent
            var resourceID = ""
            if let id = props["mID"], id.hasPrefix("id/") { resourceID = package + ":" + id }
            func nonNull(_ key: String) -> String { let v = props[key] ?? ""; return v == "null" ? "" : v }
            let node = Node(id: nextID, className: className, resourceID: resourceID, text: nonNull("text:mText"),
                            contentDescription: nonNull("accessibility:getContentDescription()"),
                            bounds: bounds, hidden: hidden, depth: depth, viewHash: hash, properties: props)
            nextID += 1
            if let parent { parent.add(node) } else { roots.append(node) }
            stack.append(node)
        }
        guard sawDone || !roots.isEmpty else { throw ParseError(L("View tree is empty: %@", String(decoding: data.prefix(160), as: UTF8.self))) }
        return roots
    }

    /// One window per dump, later windows (dialogs, popups) on top.
    public static func parseViewDumps(_ dumps: [(window: String, data: Data)], package: String, isCancelled: () -> Bool = { false }) throws -> Snapshot {
        var nextID = 0
        let windows = try dumps.enumerated().map { index, dump in
            Window(id: index, title: viewRootTitle(dump.window), type: "APPLICATION", layer: index,
                   roots: try parseViewDump(dump.data, package: package, nextID: &nextID, isCancelled: isCancelled))
        }
        return Snapshot(windows: windows, boundsKind: .layout, boundsCompleteness: .full)
    }

    /// `com.app/com.app.ui.HomeActivity/android.view.ViewRootImpl@a7425d3` -> `HomeActivity`.
    public static func viewRootTitle(_ name: String) -> String {
        let parts = name.split(separator: "/")
        guard parts.count >= 3 else { return name }
        return parts[1].split(separator: ".").last.map(String.init) ?? String(parts[1])
    }

    // MARK: Typed properties

    public struct Insets: Equatable, Sendable {
        public let left: Int, top: Int, right: Int, bottom: Int
        public init(left: Int, top: Int, right: Int, bottom: Int) {
            self.left = left; self.top = top; self.right = right; self.bottom = bottom
        }
        public var isZero: Bool { left == 0 && top == 0 && right == 0 && bottom == 0 }
    }

    public enum Measure {
        public enum Axis: Sendable { case horizontal, vertical }
        public enum Kind: Sendable { case gap, leading, trailing }
    }

    /// One distance between two views, in screen px. Horizontal lines run at `y1 == y2`.
    public struct MeasureLine: Equatable, Sendable {
        public let axis: Measure.Axis
        public let kind: Measure.Kind
        public let x1: Int, y1: Int, x2: Int, y2: Int
        public var length: Int { axis == .horizontal ? x2 - x1 : y2 - y1 }
    }

    /// Relation of two selected rectangles. This deliberately describes geometry
    /// only; it does not attribute padding or layout causes.
    public static func relation(from a: Rect, to b: Rect) -> RectRelation {
        if a == b { return .equal }
        if a.contains(b) || b.contains(a) { return .contains }
        let ix = min(a.maxX, b.maxX) - max(a.x, b.x)
        let iy = min(a.maxY, b.maxY) - max(a.y, b.y)
        if ix > 0 && iy > 0 { return .overlapping }
        if a.maxX == b.x || b.maxX == a.x || a.maxY == b.y || b.maxY == a.y { return .touching }
        return .separate
    }

    /// Small gaps cannot fit one label per line. Returns a single compact string
    /// (`↔ 3.7 · ↕ 4.3 dp`) only when the lines are crowded; otherwise nil and
    /// the overlay keeps individual labels.
    public static func compactMeasurementSummary(_ lines: [MeasureLine], density: Int) -> String? {
        guard lines.count >= 2, density > 0 else { return nil }
        let maxLength = lines.map { abs($0.length) }.max() ?? 0
        guard dp(maxLength, density: density) < 24 else { return nil }
        let parts = lines.map { line in
            "\(symbol(for: line)) \(formatDP(dp(abs(line.length), density: density)))"
        }
        return parts.joined(separator: " · ") + " dp"
    }

    private static func symbol(for line: MeasureLine) -> String {
        switch (line.axis, line.kind) {
        case (.horizontal, .gap): return "↔"
        case (.vertical, .gap): return "↕"
        case (.horizontal, .leading): return "←"
        case (.horizontal, .trailing): return "→"
        case (.vertical, .leading): return "↑"
        case (.vertical, .trailing): return "↓"
        }
    }

    /// Positive-area intersection of two rectangles.
    public static func intersection(_ a: Rect, _ b: Rect) -> Rect? {
        let x = max(a.x, b.x), y = max(a.y, b.y)
        let maxX = min(a.maxX, b.maxX), maxY = min(a.maxY, b.maxY)
        guard maxX > x, maxY > y else { return nil }
        return Rect(x: x, y: y, width: maxX - x, height: maxY - y)
    }

    /// Distances from `a` to `b` per axis: the gap when they are apart on that axis,
    /// otherwise the offsets between their near and far edges (e.g. insets when one
    /// contains the other). Zero offsets are omitted. Lines sit in the middle of the
    /// overlap of the other axis, or through `a`'s center when there is none.
    public static func measure(from a: Rect, to b: Rect) -> [MeasureLine] {
        func mid(_ lo1: Int, _ hi1: Int, _ lo2: Int, _ hi2: Int) -> Int {
            let lo = max(lo1, lo2), hi = min(hi1, hi2)
            return lo < hi ? (lo + hi) / 2 : (lo1 + hi1) / 2
        }
        var lines: [MeasureLine] = []
        let y = mid(a.y, a.maxY, b.y, b.maxY)
        if a.maxX <= b.x {
            lines.append(MeasureLine(axis: .horizontal, kind: .gap, x1: a.maxX, y1: y, x2: b.x, y2: y))
        } else if b.maxX <= a.x {
            lines.append(MeasureLine(axis: .horizontal, kind: .gap, x1: b.maxX, y1: y, x2: a.x, y2: y))
        } else {
            if a.x != b.x { lines.append(MeasureLine(axis: .horizontal, kind: .leading, x1: min(a.x, b.x), y1: y, x2: max(a.x, b.x), y2: y)) }
            if a.maxX != b.maxX { lines.append(MeasureLine(axis: .horizontal, kind: .trailing, x1: min(a.maxX, b.maxX), y1: y, x2: max(a.maxX, b.maxX), y2: y)) }
        }
        let x = mid(a.x, a.maxX, b.x, b.maxX)
        if a.maxY <= b.y {
            lines.append(MeasureLine(axis: .vertical, kind: .gap, x1: x, y1: a.maxY, x2: x, y2: b.y))
        } else if b.maxY <= a.y {
            lines.append(MeasureLine(axis: .vertical, kind: .gap, x1: x, y1: b.maxY, x2: x, y2: a.y))
        } else {
            if a.y != b.y { lines.append(MeasureLine(axis: .vertical, kind: .leading, x1: x, y1: min(a.y, b.y), x2: x, y2: max(a.y, b.y))) }
            if a.maxY != b.maxY { lines.append(MeasureLine(axis: .vertical, kind: .trailing, x1: x, y1: min(a.maxY, b.maxY), x2: x, y2: max(a.maxY, b.maxY))) }
        }
        return lines
    }

    /// Resources whose ARGB equals `argb` exactly, alpha included.
    public static func matchExactColor(_ argb: UInt32, in resources: [ColorResource], limit: Int = 10) -> [ColorMatch] {
        Array(resources.filter { $0.argb == argb }
            .sorted { ($0.qualifier, $0.name) < ($1.qualifier, $1.name) }
            .prefix(limit).map { ColorMatch(resource: $0, distance: 0) })
    }

    public static func hexARGB(_ argb: UInt32) -> String {
        argb >> 24 == 0xFF ? String(format: "#%06X", argb & 0xFFFFFF) : String(format: "#%08X", argb)
    }
}

extension PageInspection.Node {
    private func int(_ key: String) -> Int? { properties[key].flatMap { Int($0) } }
    private func insets(_ l: String, _ t: String, _ r: String, _ b: String) -> PageInspection.Insets? {
        guard let left = int(l), let top = int(t), let right = int(r), let bottom = int(b) else { return nil }
        return PageInspection.Insets(left: left, top: top, right: right, bottom: bottom)
    }
    public var hasViewProperties: Bool { !properties.isEmpty }
    /// Resolved margins of MarginLayoutParams; nil for other layout params.
    public var margins: PageInspection.Insets? {
        insets("layout:layout_leftMargin", "layout:layout_topMargin", "layout:layout_rightMargin", "layout:layout_bottomMargin")
    }
    public var padding: PageInspection.Insets? {
        insets("padding:mPaddingLeft", "padding:mPaddingTop", "padding:mPaddingRight", "padding:mPaddingBottom")
    }
    /// `layout_width` / `layout_height` as declared: `MATCH_PARENT`, `WRAP_CONTENT` or px.
    public var layoutWidth: String? { properties["layout:layout_width"] }
    public var layoutHeight: String? { properties["layout:layout_height"] }
    public var textSizePx: Double? { properties["text:getTextSize()"].flatMap { Double($0) } }
    /// Text size divided by the scaled density, i.e. sp with the user's font scale applied.
    public var textSizeSP: Double? { properties["text:getScaledTextSize()"].flatMap { Double($0) } }
    public var textColor: UInt32? { int("text:mCurTextColor").map { UInt32(truncatingIfNeeded: $0) } }
    /// Color of a ColorDrawable background; other drawables are not exported.
    public var backgroundColor: UInt32? { int("bg_state_mUseColor").map { UInt32(truncatingIfNeeded: $0) } }
    public var alpha: Double? { properties["drawing:getAlpha()"].flatMap { Double($0) } }
    public var visibility: String? { properties["getVisibility()"] }
    public var typefaceStyle: String? { properties["text:getTypefaceStyle()"] }
}

// MARK: JDWP / DDM client

public enum JDWPViewDump {
    public struct Failure: Error, LocalizedError {
        public let message: String
        init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Window names (`pkg/Activity/ViewRootImpl@hash`) and their ViewDebug dumps,
    /// bottom window first, from a JDWP endpoint forwarded with `adb forward tcp:N jdwp:PID`.
    public static func dump(port: UInt16, timeout: TimeInterval, isCancelled: @escaping () -> Bool = { false }) throws -> [(window: String, data: Data)] {
        let connection = try Connection(port: port, timeout: timeout, isCancelled: isCancelled)
        defer { connection.close() }
        try connection.handshake()
        _ = try connection.chunk("HELO", payload: be32(1))
        let windows = try readStrings(connection.chunk("VULW", payload: Data()).body)
        guard !windows.isEmpty else { throw Failure(L("The app has no windows to dump")) }
        var result: [(String, Data)] = []
        for window in windows {
            if isCancelled() { throw CancellationError() }
            // op 1 = dump hierarchy; then window, skipChildren=0, includeProperties=1, useV2=0.
            let payload = be32(1) + jdwpString(window) + be32(0) + be32(1) + be32(0)
            let reply = try connection.chunk("VURT", payload: payload)
            if reply.type == "FAIL" {
                DiagnosticLog.shared.warning("inspector", "VURT \(window) failed: \(failMessage(reply.body))")
                continue
            }
            result.append((window, reply.body))
        }
        guard !result.isEmpty else { throw Failure(L("Dumping failed for every window")) }
        return result
    }

    static func be32(_ v: Int32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
    static func jdwpString(_ s: String) -> Data {
        var d = be32(Int32(s.utf16.count))
        for unit in s.utf16 { withUnsafeBytes(of: unit.bigEndian) { d.append(contentsOf: $0) } }
        return d
    }
    static func readInt(_ d: Data, _ offset: Int) -> Int {
        guard offset + 4 <= d.count else { return 0 }
        return d[d.startIndex + offset..<d.startIndex + offset + 4].reduce(0) { $0 << 8 | Int($1) }
    }
    static func readStrings(_ d: Data) -> [String] {
        var out: [String] = []
        var off = 4
        for _ in 0..<readInt(d, 0) {
            let n = readInt(d, off); off += 4
            guard off + 2 * n <= d.count else { break }
            let bytes = Array(d[d.startIndex + off..<d.startIndex + off + 2 * n])
            let units = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
            out.append(String(decoding: units, as: UTF16.self))
            off += 2 * n
        }
        return out
    }
    static func failMessage(_ d: Data) -> String {
        let n = readInt(d, 4)
        guard 8 + 2 * n <= d.count else { return "" }
        let bytes = Array(d.dropFirst(8).prefix(2 * n))
        return String(decoding: stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }, as: UTF16.self)
    }

    final class Connection {
        private let fd: Int32
        private var packetID: UInt32 = 0x4157_0000
        private let isCancelled: () -> Bool
        private let deadline: TimeInterval

        init(port: UInt16, timeout: TimeInterval, isCancelled: @escaping () -> Bool = { false }) throws {
            self.isCancelled = isCancelled
            deadline = ProcessInfo.processInfo.systemUptime + timeout
            if isCancelled() { throw CancellationError() }
            fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Failure(L("Unable to create a socket")) }
            var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard ok == 0 else { Darwin.close(fd); throw Failure(L("Failed to connect to adb forwarded port %@", port)) }
        }

        func close() { Darwin.close(fd) }

        private func wait(_ events: Int16) throws {
            while true {
                if isCancelled() { throw CancellationError() }
                if ProcessInfo.processInfo.systemUptime >= deadline { throw Failure(L("Timed out reading JDWP")) }
                var descriptor = pollfd(fd: fd, events: events, revents: 0)
                let result = poll(&descriptor, 1, 20)
                if result > 0 { return }
                if result < 0 && errno != EINTR { throw Failure(L("JDWP connection closed")) }
            }
        }

        private func send(_ data: Data) throws {
            try data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    try wait(Int16(POLLOUT))
                    let n = Darwin.send(fd, raw.baseAddress! + off, raw.count - off, MSG_DONTWAIT)
                    if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                    guard n > 0 else { throw Failure(L("Failed to send JDWP data")) }
                    off += n
                }
            }
        }

        private func receive(_ count: Int) throws -> Data {
            guard count >= 0, count <= 64 * 1_024 * 1_024 else { throw Failure("JDWP packet exceeds size limit") }
            var data = Data(count: count)
            var off = 0
            try data.withUnsafeMutableBytes { raw in
                while off < count {
                    try wait(Int16(POLLIN))
                    let n = recv(fd, raw.baseAddress! + off, count - off, MSG_DONTWAIT)
                    if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                    guard n > 0 else { throw Failure(n == 0 ? L("JDWP connection closed") : L("Timed out reading JDWP")) }
                    off += n
                }
            }
            return data
        }

        func handshake() throws {
            let magic = Data("JDWP-Handshake".utf8)
            try send(magic)
            let reply: Data
            do { reply = try receive(magic.count) } catch {
                throw Failure(L("JDWP handshake failed: the app is not debuggable (not a debug build), or another debugger such as Android Studio is attached to the process"))
            }
            guard reply == magic else { throw Failure(L("Unexpected JDWP handshake response")) }
        }

        /// Sends a DDM chunk (JDWP command set 199, command 1) and returns the reply chunk.
        func chunk(_ type: String, payload: Data) throws -> (type: String, body: Data) {
            packetID += 1
            let id = packetID
            var data = Data(type.utf8) + be32(Int32(payload.count)) + payload
            data = be32(Int32(11 + data.count)) + withUnsafeBytes(of: id.bigEndian) { Data($0) } + Data([0, 199, 1]) + data
            try send(data)
            while true {
                let header = try receive(11)
                let length = readInt(header, 0)
                guard length >= 11 else { throw Failure("Invalid JDWP packet length") }
                let replyID = UInt32(readInt(header, 4))
                let flags = header[header.startIndex + 8]
                let rest = try receive(max(length - 11, 0))
                // Reply packets carry an error code where commands carry set/cmd; the VM
                // also sends unsolicited DDM chunks such as APNM, which are skipped.
                guard flags & 0x80 != 0, replyID == id else { continue }
                let error = Int(header[header.startIndex + 9]) << 8 | Int(header[header.startIndex + 10])
                guard error == 0 else { throw Failure(L("JDWP error %@", error)) }
                guard rest.count >= 8 else { return ("", Data()) }
                let replyType = String(decoding: rest.prefix(4), as: UTF8.self)
                let n = readInt(rest, 4)
                return (replyType, Data(rest.dropFirst(8).prefix(n)))
            }
        }
    }
}
