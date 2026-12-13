#if os(macOS)
import XCTest
@testable import AdbyCore

final class EditorTargetTests: XCTestCase {
    private func folder(_ name: String) throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-editor-target-" + name + "-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return GitWorktrees.canonical(url.path) ?? url.path
    }

    func testActiveCheckoutWins() throws {
        let project = try folder("project")
        let worktree = try folder("worktree")
        XCTAssertEqual(EditorTarget.directory(activeCheckout: worktree, projectRoot: project), worktree)
    }

    func testFallsBackToProjectRoot() throws {
        let project = try folder("project")
        XCTAssertEqual(EditorTarget.directory(activeCheckout: "", projectRoot: project), project)
        XCTAssertEqual(EditorTarget.directory(activeCheckout: nil, projectRoot: project), project)
        XCTAssertEqual(EditorTarget.directory(activeCheckout: "   ", projectRoot: project), project)
    }

    func testEmptySelectionStaysEmpty() {
        XCTAssertEqual(EditorTarget.directory(activeCheckout: nil, projectRoot: ""), "")
    }
}
#endif
