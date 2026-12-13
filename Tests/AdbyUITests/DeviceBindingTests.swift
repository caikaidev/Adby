#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class DeviceBindingTests: XCTestCase {
    private func makeModel() throws -> (AdbyModel, UserDefaults, String, URL) {
        let suite = "DeviceBindingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-device-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defaults.set(root.path, forKey: "adby.projectPath")
        defaults.set("primary-device", forKey: "adby.selectedSerial")
        return (AdbyModel(defaults: defaults, monitorsDevices: false), defaults, root.path, root)
    }

    func testEachCheckoutKeepsItsOwnDevice() throws {
        let (model, defaults, primary, _) = try makeModel()
        defer { model.shutdown() }
        let linked = primary + "-worktree"
        defaults.set("linked-device", forKey: "adby.device.\(GitWorktrees.canonical(linked) ?? linked)")

        let primaryContext = CheckoutContext(path: primary, kind: .primary,
                                             branch: "main", head: nil, managed: false)
        let linkedContext = CheckoutContext(path: linked, kind: .linked,
                                            branch: "feature", head: nil, managed: false)

        model.updateActiveCheckout(primaryContext)
        XCTAssertEqual(model.selectedSerial, "primary-device")
        XCTAssertEqual(model.deviceSerial(for: primary), "primary-device")

        model.updateActiveCheckout(linkedContext)
        XCTAssertEqual(model.selectedSerial, "linked-device")
        XCTAssertEqual(model.deviceSerial(for: linked), "linked-device")
        XCTAssertEqual(model.deviceSerial(for: primary), "primary-device")

        model.updateActiveCheckout(primaryContext)
        XCTAssertEqual(model.selectedSerial, "primary-device")
    }

    func testNewWorktreeInheritsThePrimaryDevice() throws {
        let (model, _, primary, _) = try makeModel()
        defer { model.shutdown() }
        let unbound = primary + "-new-worktree"
        XCTAssertEqual(model.deviceSerial(for: unbound), "primary-device")
    }

    func testLegacySingleDeviceIsUsedForAnUnboundPrimaryProject() throws {
        let suite = "DeviceBindingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-device-" + UUID().uuidString)
        defaults.set(root.path, forKey: "adby.projectPath")
        defaults.set("legacy-device", forKey: "adby.selectedSerial")
        let model = AdbyModel(defaults: defaults, monitorsDevices: false)
        defer { model.shutdown() }
        XCTAssertEqual(model.selectedSerial, "legacy-device")
        XCTAssertEqual(model.deviceSerial(for: root.path), "legacy-device")
    }
}
#endif
