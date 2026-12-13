import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import AdbyCore

final class AndroidImageImportTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func write(_ path: String, _ text: String = "") throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    private func module(_ path: String = "app") throws -> AndroidResourceModule {
        try write(path + "/build.gradle.kts", #"plugins { id("com.android.application") }"#)
        let found = AndroidImageImport.modules(projectRoot: root)
        return try XCTUnwrap(found.first { $0.name == ":" + path.replacingOccurrences(of: "/", with: ":") }, "Discovered: \(found.map(\.name))")
    }
    private func image(_ name: String = "Photo.PNG", type: UTType = .png) throws -> URL {
        let url = root.appendingPathComponent(name)
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 3, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    func testDiscoversAppLibraryNestedAndRootModulesWithoutGeneratedOrJVMModules() throws {
        try write("build.gradle.kts", #"plugins { id("com.android.application") version "8.0" apply false }"#)
        _ = try module()
        try write("feature/chat/build.gradle", "apply plugin: 'com.android.library'")
        try write("core/ui/build.gradle.kts", "plugins { alias(libs.plugins.android.library) }")
        try write("core/ui/src/main/AndroidManifest.xml", "<manifest/>")
        try write("jvm/build.gradle.kts", #"plugins { kotlin("jvm") }"#)
        try write("comment/build.gradle", "// apply plugin: 'com.android.library'")
        try write("build/generated/build.gradle", "apply plugin: 'com.android.library'")
        try write(".hidden/build.gradle", "apply plugin: 'com.android.library'")
        XCTAssertEqual(AndroidImageImport.modules(projectRoot: root).map(\.name), [":app", ":core:ui", ":feature:chat"])
        try write("src/main/AndroidManifest.xml", "<manifest/>")
        XCTAssertTrue(AndroidImageImport.modules(projectRoot: root).contains { $0.name == ":" })
    }

    func testEveryDensityCopiesExactBytesToSelectedModuleOnlyAfterConfirmation() throws {
        let app = try module()
        let library = try module("feature/ui")
        let source = try image()
        let original = try Data(contentsOf: source)
        for directory in AndroidImageImport.directories {
            let target = try AndroidImageImport.destination(source: source, module: library, directory: directory, name: "icon")
            XCTAssertEqual(target.path, root.appendingPathComponent("feature/ui/src/main/res/\(directory)/icon.png").path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            XCTAssertEqual(try AndroidImageImport.importImage(source: source, module: library, directory: directory, name: "icon"), target)
            XCTAssertEqual(try Data(contentsOf: target), original)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.resourceDirectory.path))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testNamesNinePatchAndJPEGArePreserved() throws {
        let module = try module()
        XCTAssertEqual(AndroidImageImport.suggestedName(for: URL(fileURLWithPath: "/tmp/2 My-Icon.PNG")), "image_2_my_icon")
        let nine = try image("bubble.9.png")
        XCTAssertEqual(AndroidImageImport.suggestedName(for: nine), "bubble")
        XCTAssertEqual(try AndroidImageImport.importImage(source: nine, module: module, directory: "drawable", name: "chat").lastPathComponent, "chat.9.png")
        let jpeg = try image("photo.jpeg", type: .jpeg)
        let target = try AndroidImageImport.importImage(source: jpeg, module: module, directory: "drawable-nodpi", name: "photo")
        XCTAssertEqual(target.lastPathComponent, "photo.jpeg")
        XCTAssertEqual(try Data(contentsOf: target), try Data(contentsOf: jpeg))
    }

    func testRejectsInvalidNamesDirectoriesAndImagesWithoutWrites() throws {
        let module = try module()
        let source = try image()
        for name in ["", "../escape", "Upper", "a-b", "1abc", "a.png", "图", "a/b"] {
            XCTAssertThrowsError(try AndroidImageImport.importImage(source: source, module: module, directory: "drawable", name: name))
        }
        XCTAssertThrowsError(try AndroidImageImport.importImage(source: source, module: module, directory: "../../outside", name: "icon"))
        try write("fake.png", "not an image")
        try write("icon.svg", "<svg/>")
        for path in ["fake.png", "icon.svg", "missing.png"] {
            XCTAssertThrowsError(try AndroidImageImport.importImage(source: root.appendingPathComponent(path), module: module, directory: "drawable", name: "icon"))
        }
        try FileManager.default.copyItem(at: source, to: root.appendingPathComponent("wrong.jpg"))
        XCTAssertThrowsError(try AndroidImageImport.imageData(source: root.appendingPathComponent("wrong.jpg")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: module.resourceDirectory.path))
    }

    func testWebPImportPreservesEncodedBytes() throws {
        let module = try module()
        let bytes = try XCTUnwrap(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"))
        let source = root.appendingPathComponent("pixel.webp")
        try bytes.write(to: source)
        let target = try AndroidImageImport.importImage(source: source, module: module, directory: "drawable-mdpi", name: "pixel")
        XCTAssertEqual(try Data(contentsOf: target), bytes)
    }

    func testConflictsAcrossExtensionsAndNinePatchNeverOverwriteAndAllowRetry() throws {
        let module = try module()
        let source = try image()
        for existing in ["icon.xml", "icon.jpg", "icon.9.png", "icon.png"] {
            let path = "app/src/main/res/drawable/" + existing
            try write(path, "existing user data")
            XCTAssertThrowsError(try AndroidImageImport.importImage(source: source, module: module, directory: "drawable", name: "icon"))
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path)), "existing user data")
            try FileManager.default.removeItem(at: root.appendingPathComponent(path))
        }
        let target = try AndroidImageImport.importImage(source: source, module: module, directory: "drawable", name: "icon")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertThrowsError(try AndroidImageImport.importImage(source: source, module: module, directory: "drawable", name: "icon"))
        XCTAssertNoThrow(try AndroidImageImport.importImage(source: source, module: module, directory: "drawable", name: "renamed"))
    }

    func testRejectsEscapingSymlinksAndDiscoveryDoesNotFollowThem() throws {
        let module = try module()
        let source = try image()
        try FileManager.default.createDirectory(at: module.directory.appendingPathComponent("src/main"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: module.resourceDirectory, withDestinationURL: root)
        XCTAssertThrowsError(try AndroidImageImport.importImage(source: source, module: module, directory: "drawable", name: "icon"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("drawable/icon.png").path))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: module.directory)
        XCTAssertEqual(AndroidImageImport.modules(projectRoot: root).map(\.name), [":app"])
    }
}
