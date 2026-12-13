import XCTest
@testable import AdbyCore

final class AdbyNamingTests: XCTestCase {
    func testLoadsAdbyProjectConfig() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-config-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(try ProjectConfig.load(projectRoot: root).packageName, "")
        let config = ProjectConfig(packageName: "com.example.adby", actions: [
            ActionConfig(id: "restart", title: "Restart", command: "echo $ADBY_PACKAGE")
        ])
        try JSONEncoder().encode(config).write(to: root.appendingPathComponent(".adby.json"))

        let loaded = try ProjectConfig.load(projectRoot: root)
        XCTAssertEqual(loaded.packageName, "com.example.adby")
        XCTAssertEqual(loaded.actions, config.actions)
    }

    func testDefaultInstallUsesAdbyDeviceVariable() {
        XCTAssertTrue(ProjectConfig.fallback.actions[1].command.contains("$ADBY_DEVICE_SERIAL"))
    }

    func testAdbyPreferenceAndLogNames() {
        XCTAssertEqual(Localization.preferenceKey, "adby.language")
        XCTAssertEqual(DiagnosticLog.defaultDirectory.path,
                       NSHomeDirectory() + "/Library/Logs/Adby")
    }

    func testRenamedConfigHelpIsLocalized() {
        let table = Localization.loadTable(.simplifiedChinese)
        XCTAssertEqual(table["Loaded .adby.json"], "已加载 .adby.json")
        XCTAssertNotNil(table["Use Adby Prompt (Project · Branch · Device)"])
    }
}
