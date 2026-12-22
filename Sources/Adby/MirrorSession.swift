#if os(macOS)
import AVFoundation
import CoreMedia
import CryptoKit
import Darwin
import Foundation
import AdbyCore

/// One embedded mirror: pushes the bundled scrcpy-server, connects its video
/// and control sockets through `adb forward`, and feeds H.264 to a display layer.
/// State lives on the main actor; socket IO runs on background threads.
@MainActor
final class MirrorSession: ObservableObject {
    enum State: Equatable {
        case idle, launching
        case running(CGSize)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    /// Size of the decoded video frame; control positions use these coordinates.
    @Published private(set) var videoSize: CGSize = .zero
    @Published private(set) var deviceName = ""
    @Published private(set) var hasFrame = false
    let displayLayer = AVSampleBufferDisplayLayer()
    /// Called on the main actor with the error when a running or launching session ends unexpectedly.
    var onUnexpectedEnd: ((String) -> Void)?
    var onStateChange: (() -> Void)?

    private var connection: MirrorConnection?
    private let log = DiagnosticLog.shared
    let maxSize: Int
    let maxFPS: Int

    init(maxSize: Int = 1600, maxFPS: Int = 60) {
        self.maxSize = maxSize
        self.maxFPS = maxFPS
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
    }

    var isActive: Bool {
        switch state {
        case .launching, .running: return true
        case .idle, .failed: return false
        }
    }
    var serial: String? { connection?.serial }
    var scid: UInt32? { connection?.scid }

    static var bundledServerURL: URL? {
        ResourceBundleLocator.bundle(named: "Adby_Adby", anchor: MirrorSession.self)?
            .url(forResource: ScrcpyServer.resourceName, withExtension: nil, subdirectory: "scrcpy")
    }

    func start(serial: String, environment: [String: String]) {
        guard !isActive else { return }
        guard let server = Self.bundledServerURL else {
            setState(.failed(L("The bundled scrcpy-server is missing from this build.")))
            log.error("mirror", "Bundled scrcpy-server resource not found")
            return
        }
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true)
        hasFrame = false
        videoSize = .zero
        deviceName = ""
        let conn = MirrorConnection(serial: serial, environment: environment, serverURL: server,
                                    maxSize: maxSize, maxFPS: maxFPS, renderer: displayLayer.sampleBufferRenderer)
        connection = conn
        setState(.launching)
        conn.events = { [weak self, weak conn] event in
            Task { @MainActor [weak self] in
                guard let self, let conn, self.connection === conn else { return }
                self.handle(event, from: conn)
            }
        }
        conn.launch()
    }

    /// `synchronous` is for app quit: the forward is removed before returning.
    func stop(synchronous: Bool = false) {
        guard let conn = connection else {
            if case .failed = state { setState(.idle) }
            return
        }
        connection = nil
        conn.events = nil
        conn.close(reason: "stopped", synchronous: synchronous)
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true)
        hasFrame = false
        setState(.idle)
    }

    func send(_ message: Data) { connection?.send(message) }

    /// A full press of an Android key code, e.g. 3 = HOME, 4 = BACK, 187 = APP_SWITCH.
    func press(keycode: UInt32) {
        send(MirrorProtocol.injectKeycode(action: .down, keycode: keycode))
        send(MirrorProtocol.injectKeycode(action: .up, keycode: keycode))
    }

    private func handle(_ event: MirrorConnection.Event, from conn: MirrorConnection) {
        switch event {
        case .connected(let name):
            deviceName = name
        case .session(let size):
            videoSize = size
            setState(.running(size))
        case .firstFrame:
            hasFrame = true
        case .failed(let message):
            connection = nil
            conn.events = nil
            conn.close(reason: message, synchronous: false)
            hasFrame = false
            setState(.failed(message))
            onUnexpectedEnd?(message)
        }
    }

    private func setState(_ new: State) {
        guard new != state else { return }
        state = new
        onStateChange?()
    }
}

/// Owns the sockets, the `adb shell` server process and the forward for one session.
/// Every member that crosses threads is guarded by `lock`.
final class MirrorConnection: @unchecked Sendable {
    enum Event {
        case connected(String)
        case session(CGSize)
        case firstFrame
        case failed(String)
    }

    let serial: String
    private let environment: [String: String]
    private let serverURL: URL
    private let maxSize: Int
    private let maxFPS: Int
    let scid = ScrcpyServer.randomSCID()
    private let lock = NSLock()
    private var videoFD: Int32 = -1
    private var controlFD: Int32 = -1
    private var server: Process?
    private var forwardPort: Int?
    private var closed = false
    private var _events: ((Event) -> Void)?
    private let controlQueue = DispatchQueue(label: "adby.mirror.control")
    private let decoder: MirrorDecoder
    private let started = Date()
    private let log = DiagnosticLog.shared

    var events: ((Event) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _events }
        set { lock.lock(); _events = newValue; lock.unlock() }
    }

    init(serial: String, environment: [String: String], serverURL: URL, maxSize: Int, maxFPS: Int,
         renderer: AVSampleBufferVideoRenderer) {
        self.serial = serial
        self.environment = environment
        self.serverURL = serverURL
        self.maxSize = maxSize
        self.maxFPS = maxFPS
        decoder = MirrorDecoder(renderer: renderer)
    }

    private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    private func emit(_ event: Event) { events?(event) }

    private func fail(_ message: String) {
        guard !isClosed else { return }
        log.warning("mirror", "Session failed (\(serial)): \(message)")
        emit(.failed(message))
    }

    func launch() {
        Thread.detachNewThread { [self] in
            Thread.current.name = "adby.mirror.launch"
            run()
        }
    }

    private func adb(_ arguments: [String], timeout: TimeInterval = 30) -> (Int32, String) {
        let start = Date()
        let (code, data) = CommandRunner.run("adb", ["-s", serial] + arguments, environment: environment, timeout: timeout)
        let output = String(decoding: data, as: UTF8.self)
        let summary = "$ \(DiagnosticLog.commandLine("adb", ["-s", serial] + arguments)) → exit \(code) · \(DiagnosticLog.duration(since: start))"
        if code == 0 { log.debug("mirror", summary) } else { log.warning("mirror", summary + "\n" + DiagnosticLog.excerpt(output)) }
        return (code, output)
    }

    private func run() {
        guard let data = try? Data(contentsOf: serverURL),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == ScrcpyServer.sha256 else {
            return fail(L("The bundled scrcpy-server does not match its pinned checksum."))
        }
        let (pushCode, pushOutput) = adb(["push", serverURL.path, ScrcpyServer.devicePath], timeout: 60)
        guard !isClosed else { return }
        guard pushCode == 0 else { return fail(L("Couldn't copy scrcpy-server to the device: %@", Self.firstLine(pushOutput))) }

        let (forwardCode, forwardOutput) = adb(["forward", "tcp:0", "localabstract:" + ScrcpyServer.socketName(scid: scid)])
        guard forwardCode == 0, let port = Int(forwardOutput.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else {
            return fail(L("Couldn't set up the adb forward: %@", Self.firstLine(forwardOutput)))
        }
        lock.lock()
        if closed { lock.unlock(); removeForward(port, synchronous: true); return }
        forwardPort = port
        lock.unlock()

        guard startServer() else { return }
        guard let video = connectVideo(port: port) else {
            return fail(L("The mirror server didn't accept a connection. Check the device screen and try again."))
        }
        guard let control = Self.connect(port: UInt16(port)) else { return fail(L("Couldn't open the mirror control channel.")) }
        var one: Int32 = 1
        setsockopt(control, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        lock.lock()
        if closed { lock.unlock(); Darwin.close(control); return }
        controlFD = control
        forwardPort = nil
        lock.unlock()
        // Connected sockets outlive the tunnel, as with scrcpy itself.
        removeForward(port, synchronous: true)
        // The server sends the device name only once every socket is connected.
        guard let name = readDeviceName(video) else { return fail(L("The mirror connection closed during setup.")) }
        log.info("mirror", "Connected to \(name) (\(serial)) in \(DiagnosticLog.duration(since: started)) · scid \(String(format: "%08x", scid))")
        emit(.connected(name))
        Thread.detachNewThread { [self] in
            Thread.current.name = "adby.mirror.control-reader"
            drainControl(control)
        }
        readVideo(video)
    }

    private func startServer() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["adb", "-s", serial, "shell"]
            + ScrcpyServer.shellArguments(scid: scid, maxSize: maxSize, maxFPS: maxFPS)
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let log = self.log
        output.fileHandleForReading.readabilityHandler = { file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil; return }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) where !line.isEmpty {
                log.info("mirror", "server: " + line)
            }
        }
        process.terminationHandler = { [weak self] p in
            guard let self, !self.isClosed else { return }
            self.fail(L("The mirror server on the device exited (%@).", AdbyModel.describeExit(p)))
        }
        lock.lock()
        guard !closed else { lock.unlock(); return false }
        do {
            try ProcessSupervisor.shared.start(process)
            server = process
            lock.unlock()
            log.info("mirror", "Started scrcpy-server \(ScrcpyServer.version) · pid \(process.processIdentifier) · max_size \(maxSize) · max_fps \(maxFPS)")
            return true
        } catch {
            lock.unlock()
            output.fileHandleForReading.readabilityHandler = nil
            fail(L("Couldn't start the mirror server: %@", error.localizedDescription))
            return false
        }
    }

    /// The forward accepts before the server listens, so a working tunnel is
    /// only known once the server's dummy byte arrives (100 × 100 ms, like scrcpy).
    private func connectVideo(port: Int) -> Int32? {
        for _ in 0..<100 {
            if isClosed { return nil }
            if let fd = Self.connect(port: UInt16(port)) {
                Self.setReceiveTimeout(fd, seconds: 2)
                var byte: UInt8 = 0
                if recv(fd, &byte, 1, 0) == 1 {
                    lock.lock()
                    if closed { lock.unlock(); Darwin.close(fd); return nil }
                    videoFD = fd
                    lock.unlock()
                    return fd
                }
                Darwin.close(fd)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return nil
    }

    private func readDeviceName(_ fd: Int32) -> String? {
        Self.setReceiveTimeout(fd, seconds: 10)
        guard let field = Self.receiveAll(fd, count: MirrorProtocol.deviceNameLength) else { return nil }
        Self.setReceiveTimeout(fd, seconds: 0)
        return MirrorProtocol.deviceName(field)
    }

    private func readVideo(_ fd: Int32) {
        var demuxer = MirrorProtocol.Demuxer()
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        var firstFrame = true
        while true {
            let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if count <= 0 {
                if count < 0 && errno == EINTR { continue }
                return fail(L("The mirror connection closed."))
            }
            let packets: [MirrorProtocol.Packet]
            do { packets = try demuxer.feed(Data(buffer[0..<count])) }
            catch { return fail(L("The mirror stream is invalid: %@", "\(error)")) }
            for packet in packets {
                switch packet {
                case .session(let width, let height):
                    log.info("mirror", "Video session \(width)×\(height)")
                    decoder.sessionChanged()
                    emit(.session(CGSize(width: width, height: height)))
                case .config(let data):
                    decoder.configure(data)
                case .frame(let data, let key, _):
                    switch decoder.decode(data, key: key) {
                    case .displayed:
                        if firstFrame {
                            firstFrame = false
                            log.info("mirror", "First frame after \(DiagnosticLog.duration(since: started)) (\(serial))")
                            emit(.firstFrame)
                        }
                    case .needsKeyFrame:
                        send(MirrorProtocol.resetVideo())
                    case .skipped:
                        break
                    }
                }
            }
        }
    }

    /// Device → client messages (clipboard, UHID) are not used; read them so the socket never fills.
    private func drainControl(_ fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { return }
        }
    }

    func send(_ message: Data) {
        controlQueue.async { [self] in
            lock.lock()
            let fd = controlFD
            lock.unlock()
            guard fd >= 0 else { return }
            let ok = message.withUnsafeBytes { raw -> Bool in
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return false }
                    offset += n
                }
                return true
            }
            if !ok { log.debug("mirror", "Control message dropped: \(String(cString: strerror(errno)))") }
        }
    }

    func close(reason: String, synchronous: Bool) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let fds = [videoFD, controlFD].filter { $0 >= 0 }
        videoFD = -1
        controlFD = -1
        let process = server
        server = nil
        let port = forwardPort
        forwardPort = nil
        lock.unlock()
        // shutdown() wakes the blocked readers; the fds are closed after they let go.
        for fd in fds { Darwin.shutdown(fd, SHUT_RDWR) }
        log.info("mirror", "Closing session (\(serial)): \(reason)")
        let cleanup = { [self] in
            controlQueue.sync {}
            for fd in fds { Darwin.close(fd) }
            if let process {
                (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
                ProcessSupervisor.shared.stop(process)
            }
            if let port { removeForward(port, synchronous: true) }
        }
        if synchronous { cleanup() } else { DispatchQueue.global(qos: .utility).async(execute: cleanup) }
    }

    private func removeForward(_ port: Int, synchronous: Bool) {
        let work = { [self] in _ = adb(["forward", "--remove", "tcp:\(port)"], timeout: 10) }
        if synchronous { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    // MARK: Sockets

    static func connect(port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else { Darwin.close(fd); return nil }
        return fd
    }

    static func setReceiveTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func receiveAll(_ fd: Int32, count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let n = data.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + offset, count - offset, 0) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            offset += n
        }
        return data
    }

    private static func firstLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
    }
}

/// Wraps H.264 access units as `CMSampleBuffer`s for the display layer, which
/// decodes them with VideoToolbox. Used only from the video reader thread.
final class MirrorDecoder {
    enum Result { case displayed, needsKeyFrame, skipped }

    private let renderer: AVSampleBufferVideoRenderer
    private var format: CMVideoFormatDescription?
    private var parameterSets: (sps: Data, pps: Data)?
    private var waitingForKeyFrame = true

    init(renderer: AVSampleBufferVideoRenderer) { self.renderer = renderer }

    func sessionChanged() {
        waitingForKeyFrame = true
    }

    func configure(_ config: Data) {
        guard let sets = MirrorProtocol.parameterSets(config) else { return }
        updateFormat(sets)
    }

    private func updateFormat(_ sets: (sps: Data, pps: Data)) {
        if let current = parameterSets, current.sps == sets.sps, current.pps == sets.pps, format != nil { return }
        var description: CMVideoFormatDescription?
        let status = sets.sps.withUnsafeBytes { sps in
            sets.pps.withUnsafeBytes { pps in
                let pointers = [sps.bindMemory(to: UInt8.self).baseAddress!, pps.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sets.sps.count, sets.pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }
        }
        guard status == noErr, let description else {
            DiagnosticLog.shared.warning("mirror", "Invalid H.264 parameter sets (status \(status))")
            return
        }
        parameterSets = sets
        format = description
        waitingForKeyFrame = true
    }

    func decode(_ annexB: Data, key: Bool) -> Result {
        if renderer.status == .failed {
            DiagnosticLog.shared.warning("mirror", "Renderer failed: \(renderer.error?.localizedDescription ?? "unknown"); flushing")
            renderer.flush()
            waitingForKeyFrame = true
            return .needsKeyFrame
        }
        var units = MirrorProtocol.nalUnits(annexB)
        let sps = units.first { ($0.first ?? 0) & 0x1F == 7 }
        let pps = units.first { ($0.first ?? 0) & 0x1F == 8 }
        if let sps, let pps { updateFormat((sps, pps)) }
        units.removeAll { [7, 8].contains(($0.first ?? 0) & 0x1F) }
        if waitingForKeyFrame && !key { return .skipped }
        guard let format, !units.isEmpty else { return .skipped }
        var avcc = Data(capacity: annexB.count + units.count * 4)
        for unit in units {
            let n = UInt32(unit.count).bigEndian
            withUnsafeBytes(of: n) { avcc.append(contentsOf: $0) }
            avcc.append(unit)
        }
        guard let sample = Self.sampleBuffer(avcc, format: format, key: key) else { return .skipped }
        renderer.enqueue(sample)
        waitingForKeyFrame = false
        return .displayed
    }

    private static func sampleBuffer(_ data: Data, format: CMVideoFormatDescription, key: Bool) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: data.count, flags: 0, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var size = data.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            if !key {
                CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }
}
#endif
