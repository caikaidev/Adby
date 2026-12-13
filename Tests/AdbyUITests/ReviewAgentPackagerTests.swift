#if os(macOS)
import AppKit
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class ReviewAgentPackagerTests: XCTestCase {
    private func screenshot(width: Int, height: Int) -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        memset(bitmap.bitmapData!, 200, bitmap.bytesPerRow * height)
        return (try? reviewFixturePNG(bitmap)) ?? Data()
    }

    private func annotation(_ id: String, number: Int, comment: String) -> DesignReview.Annotation {
        let bounds = PageInspection.Rect(x: 40, y: 60, width: 200, height: 80)
        return DesignReview.Annotation(
            id: id, number: number, category: .layout, severity: .major,
            comment: comment, expected: "8dp",
            focus: "measure.0",
            actual: [.init(key: "measure.0", label: "Horizontal Gap", value: "12 dp (36 px)")],
            target: .init(kind: .region, locator: nil, bounds: bounds),
            crop: DesignReview.cropRect(for: bounds, screenWidth: 1080, screenHeight: 2340)
        )
    }

    func testPrepareWritesOutboxAndSelectsImages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let outbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outbox)
        }
        let repository = ReviewRepository(root: root)
        let snapshot = try await repository.openProject("/example/app")
        let png = screenshot(width: 1080, height: 2340)
        var page = DesignReview.Page(id: "P1", activity: "com.example.MainActivity", package: "com.example",
                                     fragments: [], density: 480, screenWidth: 1080, screenHeight: 2340,
                                     screenshot: "P1.png")
        page.annotations = [
            annotation("A1", number: 1, comment: "Gap is too large"),
            annotation("A2", number: 2, comment: "Gap differs"),
            annotation("A3", number: 3, comment: "Another gap")
        ]
        let saved = try await repository.apply(.addPage(page, png), to: snapshot.session.id,
                                               generation: snapshot.generation)
        let package = try await ReviewAgentPackager.prepare(
            session: saved.session, repository: repository,
            options: .init(includeImages: true, maxImages: 2), outbox: outbox
        )

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: package.markdownURL.path))
        XCTAssertTrue(fm.fileExists(atPath: package.jsonURL.path))
        XCTAssertTrue(fm.fileExists(atPath: package.folder.appendingPathComponent("images/page-1.png").path))
        XCTAssertTrue(fm.fileExists(atPath: package.folder.appendingPathComponent("images/ann-1.png").path))
        XCTAssertEqual(package.pageCount, 1)
        XCTAssertEqual(package.annotationCount, 3)
        XCTAssertEqual(package.prompt.images.map(\.number), [1, 2], "count budget wins over the third image")
        XCTAssertEqual(package.prompt.skippedImageCount, 1)
        XCTAssertGreaterThan(package.imageBytes, 0)
        XCTAssertTrue(package.prompt.markdown.contains("![#1](images/ann-1.png)"), package.prompt.markdown)
        XCTAssertTrue(package.prompt.markdown.contains("review.json"))
    }

    func testPageTreeSidecarIsCopiedVerbatim() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let outbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outbox)
        }
        let repository = ReviewRepository(root: root)
        let snapshot = try await repository.openProject("/example/app")
        let page = DesignReview.Page(id: "P1", activity: "com.example.MainActivity", package: "com.example",
                                     fragments: [], density: 480, screenWidth: 1080, screenHeight: 2340,
                                     screenshot: "P1.png", treeFile: SnapshotOracle.fileName(for: "P1"))
        let tree = Data("{\"schemaVersion\":1,\"windows\":[]}\n".utf8)
        let saved = try await repository.apply(.addPage(page, screenshot(width: 1080, height: 2340)),
                                               to: snapshot.session.id, generation: snapshot.generation)
        try repository.writeSidecar(tree, name: try XCTUnwrap(page.treeFile), sessionID: saved.session.id)

        let package = try await ReviewAgentPackager.prepare(session: saved.session, repository: repository, outbox: outbox)
        XCTAssertEqual(package.treeURLs.count, 1)
        XCTAssertEqual(package.treeURLs.first?.lastPathComponent, "P1.tree.json")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(package.treeURLs.first)), tree,
                       "The export must not re-encode the oracle")
    }

    func testTreeSidecarIsOmittedWhenTheFileIsMissing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let outbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outbox)
        }
        let repository = ReviewRepository(root: root)
        let snapshot = try await repository.openProject("/example/app")
        let page = DesignReview.Page(id: "P1", activity: nil, package: nil, fragments: [], density: nil,
                                     screenWidth: 1080, screenHeight: 2340, screenshot: "P1.png",
                                     treeFile: "P1.tree.json")
        let saved = try await repository.apply(.addPage(page, screenshot(width: 10, height: 10)),
                                               to: snapshot.session.id, generation: snapshot.generation)
        let package = try await ReviewAgentPackager.prepare(session: saved.session, repository: repository, outbox: outbox)
        XCTAssertEqual(package.treeURLs, [], "A dangling pointer must not fail the export")
    }

    func testSidecarRejectsPathTraversal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = ReviewRepository(root: root)
        let snapshot = try await repository.openProject("/example/app")
        XCTAssertThrowsError(try repository.writeSidecar(Data([1]), name: "../escape", sessionID: snapshot.session.id))
        XCTAssertThrowsError(try repository.writeSidecar(Data([1]), name: ".hidden", sessionID: snapshot.session.id))
    }

    func testSingleAnnotationPackageOnlyContainsThatIssue() async throws {        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let outbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outbox)
        }
        let repository = ReviewRepository(root: root)
        let snapshot = try await repository.openProject("/example/app")
        var page = DesignReview.Page(id: "P1", activity: "com.example.MainActivity", package: "com.example",
                                     fragments: [], density: 480, screenWidth: 1080, screenHeight: 2340,
                                     screenshot: "P1.png")
        page.annotations = [annotation("A1", number: 1, comment: "Gap is too large"),
                            annotation("A2", number: 2, comment: "Gap differs")]
        let saved = try await repository.apply(.addPage(page, screenshot(width: 1080, height: 2340)),
                                               to: snapshot.session.id, generation: snapshot.generation)
        let package = try await ReviewAgentPackager.prepare(
            session: saved.session, repository: repository, annotationID: "A2", outbox: outbox
        )
        XCTAssertTrue(package.isSingleAnnotation)
        XCTAssertEqual(package.annotationCount, 1)
        XCTAssertEqual(package.prompt.images.map(\.number), [2])
        XCTAssertFalse(package.prompt.markdown.contains("#1"), package.prompt.markdown)
        XCTAssertTrue(package.prompt.markdown.contains("![#2](images/ann-2.png)"))
    }
}
#endif
