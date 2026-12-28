import XCTest
@testable import AdbyCore

final class ResourceBundleLocatorTests: XCTestCase {
    private final class Anchor {}

    func testFindsBundleInFirstMatchingDirectoryAndMissesWithoutCrashing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Contents/Resources")
        let macOS = root.appendingPathComponent("Contents/MacOS")
        for dir in [resources, macOS] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("Demo_Demo.bundle"),
                                                    withIntermediateDirectories: true)
        }
        let found = try XCTUnwrap(ResourceBundleLocator.bundle(named: "Demo_Demo", in: [resources, macOS]))
        XCTAssertEqual(found.bundleURL.standardizedFileURL.deletingLastPathComponent().path,
                       resources.standardizedFileURL.path)
        let fromMacOS = try XCTUnwrap(ResourceBundleLocator.bundle(named: "Demo_Demo",
                                                                   in: [root.appendingPathComponent("none"), macOS]))
        XCTAssertTrue(fromMacOS.bundleURL.path.contains("Contents/MacOS"))
        XCTAssertNil(ResourceBundleLocator.bundle(named: "Missing_Missing", in: [resources, macOS]))
    }

    func testSearchIncludesExecutableDirectoryAndOverride() throws {
        let dirs = ResourceBundleLocator.searchDirectories(anchor: Anchor.self,
                                                           environment: ["PACKAGE_RESOURCE_BUNDLE_PATH": "/tmp/override"])
        XCTAssertEqual(dirs.first?.path, "/tmp/override")
        let executableDir = try XCTUnwrap(Bundle.main.executableURL?.resolvingSymlinksInPath()
            .deletingLastPathComponent().standardizedFileURL.path)
        XCTAssertTrue(dirs.map { $0.standardizedFileURL.path }.contains(executableDir))
        XCTAssertEqual(Set(dirs.map { $0.standardizedFileURL.path }).count, dirs.count)
    }

    func testSearchIncludesDirectoryBesideXCTestBundle() {
        let testBundle = Bundle(for: Anchor.self).bundleURL
        XCTAssertEqual(testBundle.pathExtension, "xctest")
        let dirs = ResourceBundleLocator.searchDirectories(anchor: Anchor.self, environment: [:])
        let products = testBundle.deletingLastPathComponent().standardizedFileURL.path
        XCTAssertTrue(dirs.map { $0.standardizedFileURL.path }.contains(products))
    }

    func testCoreLocalizationBundleResolvesInTests() {
        XCTAssertFalse(Localization.loadTable(.simplifiedChinese).isEmpty)
    }
}
