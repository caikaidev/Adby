import XCTest
@testable import AdbyCore

final class AdbyCoreTests: XCTestCase {
    func testDeviceParser() {
        let input = """
        List of devices attached
        ABC123 device product:panther model:Pixel_7 device:panther transport_id:1
        emulator-5554 offline
        """
        let devices = DeviceParser.parse(input)
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices[0].serial, "ABC123")
        XCTAssertEqual(devices[0].model, "Pixel 7")
        XCTAssertTrue(devices[0].ready)
        XCTAssertFalse(devices[1].ready)
    }

    func testLogcatParserWithAndWithoutUID() {
        let oldLine = "11-09 14:35:00.100  1234  5678 E MyApp: FATAL EXCEPTION"
        let entry = LogcatEntry(oldLine, associatedPackage: "com.example.demo", processName: "com.example.demo")
        XCTAssertEqual(entry.pid, 1234)
        XCTAssertNil(entry.uid)
        XCTAssertEqual(entry.level, "E")
        XCTAssertTrue(entry.matches(search: "fatal", minimumLevel: "W", package: "com.example.demo"))
        XCTAssertFalse(entry.matches(search: "", minimumLevel: "F", package: "com.example.demo"))
        XCTAssertFalse(entry.matches(search: "", minimumLevel: "ALL", package: "com.example.other"))

        let uidLine = "11-09 14:35:00.100  u0_a234  4578  5678 D PushService: received"
        let child = LogcatEntry(uidLine, associatedPackage: "com.example.demo", processName: "com.example.demo:push")
        XCTAssertEqual(child.uid, 10234)
        XCTAssertEqual(child.pid, 4578)
        XCTAssertEqual(child.level, "D")
        XCTAssertTrue(child.matches(search: "push", minimumLevel: "D", package: "com.example.demo",
            processNames: ["com.example.demo:push"]))
        XCTAssertFalse(child.matches(search: "", minimumLevel: "D", package: "com.example.demo",
            processNames: ["com.example.demo"]))
    }

    func testPackageInventoryAndDebuggableFlag() {
        let packages = """
        package:com.example.release uid:10235
        package:com.example.demo uid:10234
        package:com.example.unknown uid:10236
        """
        let dump = """
        Some other section:
          Package [com.example.unknown] (123):
            flags=[ DEBUGGABLE ]
        Packages:
          Package [com.example.demo] (abc):
            appId=10234
            flags=[ HAS_CODE DEBUGGABLE ALLOW_CLEAR_USER_DATA ]
          Package [com.example.release] (def):
            appId=10235
            pkgFlags=[ HAS_CODE ALLOW_BACKUP ]
        Hidden system packages:
          Package [com.example.release] (old):
            flags=[ DEBUGGABLE ]
        """
        let parsed = PackageDiscovery.parse(packages, packageDump: dump)
        XCTAssertEqual(parsed.map(\.name), ["com.example.demo", "com.example.release", "com.example.unknown"])
        XCTAssertEqual(parsed[0].debuggable, true)
        XCTAssertEqual(parsed[0].uid, 10234)
        XCTAssertEqual(parsed[1].debuggable, false)
        XCTAssertNil(parsed[2].debuggable)
    }

    func testMultiProcessAndUserUids() {
        XCTAssertEqual(AndroidIdentity.uid(from: "u0_a234"), 10234)
        XCTAssertEqual(AndroidIdentity.uid(from: "u10_a234"), 1_010_234)
        let output = """
        PID NAME UID
        1234 com.example.demo u0_a234
        1235 com.example.demo:push 10234
        1236 com.example.demo2 10236
        1237 com.vendor.shared 10234
        1250 com.android.system 1000
        """
        let processes = ProcessDiscovery.parse(output)
        let app = InstalledApp(name: "com.example.demo", uid: 10234, debuggable: true)
        XCTAssertEqual(processes.filter { ProcessDiscovery.matches($0, package: app) }.map(\.pid), [1234, 1235, 1237])
    }

    func testDeviceSelectionDoesNotFailoverToAnotherDevice() {
        let a = ConnectedDevice(serial: "AAA", state: "device", model: "Pixel")
        let b = ConnectedDevice(serial: "BBB", state: "device", model: "Samsung")
        let transition = DeviceSelectionTransition.resolve(selection: "AAA", before: [a, b], after: [b])
        XCTAssertEqual(transition.serial, "AAA")
        XCTAssertTrue(transition.disconnected)
        XCTAssertFalse(transition.isReady)
        XCTAssertFalse(transition.selectionChanged)
    }

    func testDeviceReconnectAndOfflineState() {
        let offline = ConnectedDevice(serial: "AAA", state: "offline", model: "Pixel")
        let online = ConnectedDevice(serial: "AAA", state: "device", model: "Pixel")
        let lost = DeviceSelectionTransition.resolve(selection: "AAA", before: [online], after: [offline])
        XCTAssertTrue(lost.disconnected)
        let back = DeviceSelectionTransition.resolve(selection: "AAA", before: [offline], after: [online])
        XCTAssertTrue(back.reconnected)
        XCTAssertTrue(back.isReady)
        XCTAssertEqual(back.serial, "AAA")
    }

    func testInitialAutoSelectOnlyReadyDevice() {
        let offline = ConnectedDevice(serial: "AAA", state: "unauthorized", model: "Pixel")
        let online = ConnectedDevice(serial: "BBB", state: "device", model: "Samsung")
        let choice = DeviceSelectionTransition.resolve(selection: "", before: [], after: [offline, online])
        XCTAssertEqual(choice.serial, "BBB")
        XCTAssertTrue(choice.selectionChanged)
        XCTAssertTrue(choice.reconnected)
        let none = DeviceSelectionTransition.resolve(selection: "", before: [], after: [offline])
        XCTAssertEqual(none.serial, "")
        let manuallyCleared = DeviceSelectionTransition.resolve(selection: "", before: [], after: [online], autoSelectIfEmpty: false)
        XCTAssertEqual(manuallyCleared.serial, "")
    }

    func testScriptsRequireOnlineDeviceByDefault() throws {
        let legacy = Data(#"{"package":"com.example.demo","actions":[{"id":"install","title":"Install","command":"./install.sh"}]}"#.utf8)
        let config = try JSONDecoder().decode(ProjectConfig.self, from: legacy)
        XCTAssertTrue(config.actions[0].requiresDevice)
        XCTAssertFalse(ProjectConfig.fallback.actions[0].requiresDevice)
        XCTAssertTrue(ProjectConfig.fallback.actions[1].requiresDevice)
        let explicit = Data(#"{"package":"com.example.demo","actions":[{"id":"build","title":"Build","command":"./gradlew build","requiresDevice":false}]}"#.utf8)
        let onlyBuild = try JSONDecoder().decode(ProjectConfig.self, from: explicit)
        XCTAssertFalse(onlyBuild.actions[0].requiresDevice)
    }

    func testConfigRoundTrip() throws {
        let conf = ProjectConfig(packageName: "com.example.demo", actions: [
            ActionConfig(id: "install", title: "Install", command: "./scripts/install.sh")
        ])
        let data = try JSONEncoder().encode(conf)
        let decoded = try JSONDecoder().decode(ProjectConfig.self, from: data)
        XCTAssertEqual(decoded.packageName, "com.example.demo")
        XCTAssertEqual(decoded.actions.first?.id, "install")
        let withoutConfirmation = Data(#"{"package":"com.example.demo","actions":[{"id":"test","title":"Test","command":"echo yes"}]}"#.utf8)
        let second = try JSONDecoder().decode(ProjectConfig.self, from: withoutConfirmation)
        XCTAssertEqual(second.actions.first?.confirm, false)
    }
}

final class LogcatStreamBufferTests: XCTestCase {
    func testChunkBoundaryAndUTF8() {
        let buffer = LogcatStreamBuffer(maxBufferedLines: 20)
        let content = Data("第一条🌟\n第二条\n".utf8)
        let split = Data("第一条".utf8).count + 2 // split inside emoji
        buffer.append(content.prefix(split))
        XCTAssertTrue(buffer.drainLatest(maxLines: 10).lines.isEmpty)
        buffer.append(content.dropFirst(split))
        XCTAssertEqual(buffer.drainLatest(maxLines: 10).lines, ["第一条🌟", "第二条"])
    }

    func testRetainsNewestAndReportsDropped() {
        let buffer = LogcatStreamBuffer(maxBufferedLines: 3)
        buffer.append(Data("1\n2\n3\n4\n5\n".utf8))
        let batch = buffer.drainLatest(maxLines: 2)
        XCTAssertEqual(batch.lines, ["4", "5"])
        XCTAssertEqual(batch.dropped, 3)
        XCTAssertEqual(buffer.drainLatest(maxLines: 2).lines, [])
    }

    func testReset() {
        let buffer = LogcatStreamBuffer()
        buffer.append(Data("partial".utf8))
        buffer.reset()
        buffer.append(Data("complete\n".utf8))
        XCTAssertEqual(buffer.drainLatest(maxLines: 10).lines, ["complete"])
    }
}
