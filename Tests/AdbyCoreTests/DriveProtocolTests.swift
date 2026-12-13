import XCTest
import Foundation
#if canImport(Darwin)
import Darwin
#endif
@testable import AdbyCore

final class DriveCLIParserTests: XCTestCase {
    func testOpenParsesPathAndFlags() throws {
        let command = try DriveCLIParser.parse([
            "open", "~/App", "--page", "changes", "--tab", "new",
            "--cwd", "/tmp", "--command", "sleep 5", "--wait", "started",
            "--timeout", "30", "--json", "--no-focus"
        ])
        guard case .open(let open) = command else { return XCTFail("Expected open") }
        XCTAssertEqual(open.target, "~/App")
        XCTAssertEqual(open.page, .changes)
        XCTAssertEqual(open.tab, .new)
        XCTAssertEqual(open.cwd, "/tmp")
        XCTAssertEqual(open.command, "sleep 5")
        XCTAssertEqual(open.wait, .started)
        XCTAssertEqual(open.timeout, 30)
        XCTAssertTrue(open.timeoutWasExplicit)
        XCTAssertTrue(open.json)
        XCTAssertFalse(open.focus)
    }

    func testOpenDefaults() throws {
        guard case .open(let open) = try DriveCLIParser.parse(["open", "/tmp"]) else {
            return XCTFail("Expected open")
        }
        XCTAssertEqual(open.page, .terminal)
        XCTAssertEqual(open.wait, .ready)
        XCTAssertNil(open.tab)
        XCTAssertEqual(open.timeout, 15)
        XCTAssertFalse(open.timeoutWasExplicit)
        XCTAssertTrue(open.focus)
    }

    func testRequestIDIsAcceptedForScriptedRetries() throws {
        guard case .open(let open) = try DriveCLIParser.parse(["open", "/tmp", "--id", "retry-1"]) else {
            return XCTFail("Expected open")
        }
        XCTAssertEqual(open.requestID, "retry-1")
        XCTAssertThrowsError(try DriveCLIParser.parse(["open", "/tmp", "--id", "  "]))
    }

    func testUnknownPageIsBadRequest() {
        XCTAssertThrowsError(try DriveCLIParser.parse(["open", "/tmp", "--page", "sideways"])) { error in
            guard case DriveCLIError.badRequest = error else { return XCTFail("\(error)") }
        }
    }

    func testCaptureRequiresInspect() {
        XCTAssertThrowsError(try DriveCLIParser.parse(["open", "/tmp", "--wait", "capture"])) { error in
            guard case DriveCLIError.badRequest = error else { return XCTFail("\(error)") }
        }
        XCTAssertNoThrow(try DriveCLIParser.parse(["open", "/tmp", "--page", "inspect", "--wait", "capture"]))
    }

    func testExitWaitRequiresCommand() {
        XCTAssertThrowsError(try DriveCLIParser.parse(["open", "/tmp", "--wait", "exit"])) { error in
            guard case DriveCLIError.badRequest = error else { return XCTFail("\(error)") }
        }
        XCTAssertNoThrow(try DriveCLIParser.parse(["open", "/tmp", "--command", "true", "--wait", "exit"]))
    }

    func testMissingFlagValueIsRejected() {
        XCTAssertThrowsError(try DriveCLIParser.parse(["open", "/tmp", "--page"]))
        XCTAssertThrowsError(try DriveCLIParser.parse(["open", "--page", "changes"]))
    }

    func testBindUnbindList() throws {
        guard case .bind(let alias, let path) = try DriveCLIParser.parse(["bind", "proj", "~/App"]) else {
            return XCTFail("Expected bind")
        }
        XCTAssertEqual(alias, "proj")
        XCTAssertEqual(path, "~/App")
        guard case .unbind(let removed) = try DriveCLIParser.parse(["unbind", "proj"]) else {
            return XCTFail("Expected unbind")
        }
        XCTAssertEqual(removed, "proj")
        guard case .list(let json) = try DriveCLIParser.parse(["list", "--json"]) else {
            return XCTFail("Expected list")
        }
        XCTAssertTrue(json)
        XCTAssertThrowsError(try DriveCLIParser.parse(["bind", "a/b", "/tmp"]))
    }

    func testHelpAndVersion() throws {
        XCTAssertEqual(try DriveCLIParser.parse(["help"]), .help)
        XCTAssertEqual(try DriveCLIParser.parse(["--version"]), .version)
        XCTAssertThrowsError(try DriveCLIParser.parse([]))
        XCTAssertThrowsError(try DriveCLIParser.parse(["nope"]))
    }
}

final class DriveAliasStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-aliases-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testBindOverwriteRemoveAndReload() throws {
        let url = directory.appendingPathComponent("cli.json")
        var store = DriveAliasStore(url: url)
        XCTAssertNil(try store.bind(alias: "proj", path: "/tmp"))
        let previous = try store.bind(alias: "proj", path: directory.path)
        XCTAssertEqual(previous?.path, "/tmp")
        XCTAssertEqual(store.resolve("proj"), directory.path)
        XCTAssertTrue(store.exists("proj"))

        let reloaded = DriveAliasStore.load(url: url)
        XCTAssertEqual(reloaded.resolve("proj"), directory.path)

        XCTAssertTrue(try reloaded.entries.isEmpty == false)
        var mutable = reloaded
        XCTAssertTrue(try mutable.remove(alias: "proj"))
        XCTAssertFalse(try mutable.remove(alias: "proj"))
        XCTAssertTrue(DriveAliasStore.load(url: url).entries.isEmpty)
    }

    func testMissingAliasIsNotReportedAsExisting() throws {
        var store = DriveAliasStore(url: directory.appendingPathComponent("cli.json"))
        try store.bind(alias: "gone", path: directory.appendingPathComponent("nope").path)
        XCTAssertFalse(store.exists("gone"))
    }
}

final class DrivePathResolverTests: XCTestCase {
    func testCanonicalResolvesRelativeAndMissingPaths() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-path-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sub = directory.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        XCTAssertEqual(DrivePathResolver.canonical("sub", relativeTo: directory),
                       sub.resolvingSymlinksInPath().path)
        XCTAssertNil(DrivePathResolver.canonical("missing", relativeTo: directory))
        XCTAssertNil(DrivePathResolver.canonical(""))
    }

    func testAliasWinsOnlyWithoutSlash() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-path-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var store = DriveAliasStore(url: directory.appendingPathComponent("cli.json"))
        try store.bind(alias: "proj", path: directory.path)

        XCTAssertEqual(DrivePathResolver.resolveTarget("proj", store: store),
                       directory.resolvingSymlinksInPath().path)
        XCTAssertNil(DrivePathResolver.resolveTarget("proj/sub", store: store))
    }
}

final class DriveExitCodeTests: XCTestCase {
    func testErrorCodesMapToStableExitCodes() {
        XCTAssertEqual(DriveExitCode.forErrorCode(DriveErrorCode.badRequest), .badRequest)
        XCTAssertEqual(DriveExitCode.forErrorCode(DriveErrorCode.noProject), .noProject)
        XCTAssertEqual(DriveExitCode.forErrorCode(DriveErrorCode.needsGit), .noProject)
        XCTAssertEqual(DriveExitCode.forErrorCode(DriveErrorCode.timeout), .timeout)
        XCTAssertEqual(DriveExitCode.forErrorCode(DriveErrorCode.limitReached), .limitReached)
        XCTAssertEqual(DriveExitCode.forErrorCode(DriveErrorCode.unsupported), .unsupported)
        XCTAssertEqual(DriveExitCode.forErrorCode("somethingNew"), .badRequest)
        XCTAssertEqual(DriveExitCode.ok.rawValue, 0)
        XCTAssertEqual(DriveExitCode.usage.rawValue, 2)
    }
}

final class DriveWireTests: XCTestCase {
    func testRequestAndResponseRoundTripAsOneLine() throws {
        let params = DriveOpenParams(
            project: DriveProjectRef(path: "/tmp", alias: "tmp"),
            route: DriveRoute(page: .inspect),
            terminal: DriveTerminalSpec(cwd: "/tmp", command: "true", env: ["A": "B"], tab: .new),
            wait: .capture, focus: false, timeoutMs: 1234)
        let request = DriveRequest(id: "abc", method: .open, params: params)
        let data = try DriveWire.encode(request)
        XCTAssertEqual(data.last, DriveWire.newline)
        XCTAssertEqual(try DriveWire.decodeRequest(data), request)

        let result = DriveOpenResult(project: "/tmp", repository: "/tmp", page: .inspect,
                                     pageApplied: .inspect, terminals: true,
                                     tab: DriveTabState(created: true, pid: 42, state: "running"),
                                     capture: DriveCaptureState(ok: true, backend: "JDWP", nodeCount: 7),
                                     openTabs: 2)
        let response = DriveResponse(id: "abc", result: result)
        let encoded = try DriveWire.encode(response)
        XCTAssertEqual(encoded.last, DriveWire.newline)
        let decoded = try JSONDecoder.drive.decode(DriveResponse.self, from: encoded.dropLast())
        XCTAssertEqual(decoded, response)
    }

    func testFailureResponseShape() throws {
        let response = DriveResponse.failure(id: "x", code: DriveErrorCode.needsGit, message: "no git")
        let decoded = try JSONDecoder.drive.decode(DriveResponse.self, from: try DriveWire.encode(response))
        XCTAssertFalse(decoded.ok)
        XCTAssertNil(decoded.result)
        XCTAssertEqual(decoded.error?.code, "needsGit")
    }
}

final class DriveResultCacheTests: XCTestCase {
    func testCachesWithinTTLAndExpires() {
        let cache = DriveResultCache(ttl: 60)
        let response = DriveResponse(id: "a", result: DriveOpenResult(
            project: "/tmp", repository: "/tmp", page: .terminal,
            pageApplied: .terminal, terminals: true))
        let now = Date()
        XCTAssertNil(cache.cached("a", now: now))
        cache.store(response, now: now)
        XCTAssertEqual(cache.cached("a", now: now.addingTimeInterval(30)), response)
        XCTAssertNil(cache.cached("a", now: now.addingTimeInterval(61)))
    }

    func testEvictsOldestBeyondCapacity() {
        let cache = DriveResultCache(ttl: 60, capacity: 2)
        let now = Date()
        for (index, id) in ["a", "b", "c"].enumerated() {
            cache.store(DriveResponse(id: id, result: DriveOpenResult(
                project: "/tmp", repository: "/tmp", page: .terminal,
                pageApplied: .terminal, terminals: true)),
                now: now.addingTimeInterval(Double(index)))
        }
        XCTAssertNil(cache.cached("a", now: now.addingTimeInterval(3)))
        XCTAssertNotNil(cache.cached("c", now: now.addingTimeInterval(3)))
    }
}

final class DriveClientTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        // Unix socket paths are capped near 104 bytes, so keep this one short.
        directory = URL(fileURLWithPath: "/tmp/adby-sock-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testMissingSocketIsNotListeningAndSendFails() {
        let url = directory.appendingPathComponent("absent.sock")
        XCTAssertFalse(DriveClient.isListening(url))
        XCTAssertThrowsError(try DriveClient.send(DriveRequest(id: "x"), socketURL: url, timeout: 1))
        XCTAssertFalse(DriveClient.waitForSocket(url, timeout: 0.1))
    }

    func testClientExchangesOneLineRequestAndResponse() throws {
        let url = directory.appendingPathComponent("drive.sock")
        let server = try FakeServer(socketPath: url.path)
        defer { server.stop() }
        server.start { requestLine in
            let request = try DriveWire.decodeRequest(requestLine)
            let result = DriveOpenResult(project: "/tmp", repository: "/tmp",
                                         page: .changes, pageApplied: .changes,
                                         terminals: true, openTabs: 1)
            return try DriveWire.encode(DriveResponse(id: request.id, result: result))
        }
        XCTAssertTrue(DriveClient.isListening(url))
        let response = try DriveClient.send(DriveRequest(id: "roundtrip"), socketURL: url, timeout: 5)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.id, "roundtrip")
        XCTAssertEqual(response.result?.pageApplied, .changes)
    }

    func testMalformedServerResponseIsRejected() throws {
        let url = directory.appendingPathComponent("bad.sock")
        let server = try FakeServer(socketPath: url.path)
        defer { server.stop() }
        server.start { _ in Data("not json\n".utf8) }
        XCTAssertThrowsError(try DriveClient.send(DriveRequest(id: "x"), socketURL: url, timeout: 5)) { error in
            guard case DriveClientError.protocolViolation = error else { return XCTFail("\(error)") }
        }
    }
}

/// Minimal one-shot NDJSON server for client tests.
private final class FakeServer {
    private var descriptor: Int32 = -1
    private let path: String

    init(socketPath: String) throws {
        path = socketPath
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        guard socketPath.utf8.count < 104 else {
            close(descriptor)
            throw POSIXError(.ENAMETOOLONG)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(socketPath.utf8)) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(descriptor, 4) == 0 else {
            close(descriptor)
            throw POSIXError(.EIO)
        }
    }

    func start(handler: @escaping (Data) throws -> Data) {
        let listener = descriptor
        Thread.detachNewThread {
            // `isListening` probes connect and close without sending; skip those
            // rather than letting them consume the single real request.
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                var request = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = read(client, &buffer, buffer.count)
                    if count <= 0 { break }
                    request.append(contentsOf: buffer[0..<count])
                    if request.last == DriveWire.newline { break }
                }
                if request.isEmpty {
                    close(client)
                    continue
                }
                if let response = try? handler(request) {
                    response.withUnsafeBytes { raw in
                        var offset = 0
                        while offset < raw.count {
                            let written = write(client, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                            if written <= 0 { break }
                            offset += written
                        }
                    }
                }
                close(client)
                return
            }
        }
    }

    func stop() {
        if descriptor >= 0 {
            close(descriptor)
            descriptor = -1
        }
        unlink(path)
    }
}
