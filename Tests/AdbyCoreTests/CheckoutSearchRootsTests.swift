#if os(macOS)
import XCTest
@testable import AdbyCore

final class CheckoutSearchRootsTests: XCTestCase {
    private func folder(_ name: String, under base: URL) throws -> String {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return GitWorktrees.canonical(url.path) ?? url.path
    }

    private func temporaryBase() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("adby-checkout-roots-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return base
    }

    func testPrimaryUsesProjectRootAndExtraRoots() throws {
        let base = try temporaryBase()
        let project = try folder("Project", under: base)
        let shared = try folder("Shared", under: base)
        let config = ProjectConfig(packageName: "", actions: [],
                                   sourceRoots: ["../Shared", "/definitely/not/here"])
        let roots = CheckoutSearchRoots.roots(checkout: project, isPrimary: true,
                                              projectRoot: project, config: config)
        XCTAssertEqual(roots, [project, shared])
    }

    func testLinkedWorktreeSearchesItsOwnFolder() throws {
        let base = try temporaryBase()
        let project = try folder("Project", under: base)
        let worktree = try folder("Project-feature", under: base)
        let sibling = try folder("Sibling", under: base)
        try "x".write(to: URL(fileURLWithPath: worktree).appendingPathComponent("Local.kt"),
                      atomically: true, encoding: .utf8)
        let config = ProjectConfig(packageName: "", actions: [], sourceRoots: [sibling])
        let roots = CheckoutSearchRoots.roots(checkout: worktree, isPrimary: false,
                                              projectRoot: project, config: config)
        XCTAssertEqual(roots, [worktree, sibling])
        XCTAssertFalse(roots.contains(project))
    }

    func testMissingProjectYieldsNoRoots() {
        let config = ProjectConfig(packageName: "", actions: [])
        XCTAssertEqual(CheckoutSearchRoots.roots(checkout: "", isPrimary: false,
                                                 projectRoot: "", config: config), [])
    }

    func testDuplicateExtraRootIsDropped() throws {
        let base = try temporaryBase()
        let project = try folder("Project", under: base)
        let config = ProjectConfig(packageName: "", actions: [], sourceRoots: ["."])
        XCTAssertEqual(CheckoutSearchRoots.roots(checkout: project, isPrimary: true,
                                                 projectRoot: project, config: config), [project])
    }
}
#endif
