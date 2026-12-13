import XCTest
@testable import AdbyCore

final class ApplicationIdDetectorTests: XCTestCase {
    func testParsesKotlinAndGroovySyntax() {
        XCTAssertEqual(ApplicationIdDetector.parse("""
            android {
                namespace = "dev.example.ns"
                defaultConfig {
                    applicationId = "dev.example.app"
                }
            }
            """), "dev.example.app")
        XCTAssertEqual(ApplicationIdDetector.parse("defaultConfig {\n    applicationId 'com.example.groovy'\n}"), "com.example.groovy")
    }

    func testIgnoresSuffixCommentsAndNonLiterals() {
        XCTAssertNil(ApplicationIdDetector.parse("    applicationIdSuffix = \".debug\""))
        XCTAssertNil(ApplicationIdDetector.parse("    // applicationId = \"com.example.old\""))
        XCTAssertNil(ApplicationIdDetector.parse("    applicationId = libs.versions.appId.get()"))
    }

    func testDetectPrefersAppModule() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (module, id) in [("app", "com.example.main"), ("aaa-sample", "com.example.sample")] {
            let dir = root.appendingPathComponent(module)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "android { defaultConfig { \n applicationId = \"\(id)\" \n } }".write(
                to: dir.appendingPathComponent("build.gradle.kts"), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(ApplicationIdDetector.detect(projectRoot: root.path), "com.example.main")
        try FileManager.default.removeItem(at: root.appendingPathComponent("app"))
        XCTAssertEqual(ApplicationIdDetector.detect(projectRoot: root.path), "com.example.sample")
        try FileManager.default.removeItem(at: root.appendingPathComponent("aaa-sample"))
        XCTAssertNil(ApplicationIdDetector.detect(projectRoot: root.path))
    }
}
