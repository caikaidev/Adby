#if os(macOS)
import AppKit
import SwiftUI
import XCTest
import AdbyCore
@testable import Adby

/// Renders the native hook panel while a real fixture hook is waiting for Y/N.
@MainActor
final class HookReviewViewTests: XCTestCase {
    func testNativeReviewPanelRendersWhileHookWaits() async throws {
        _ = NSApplication.shared
        let root = try repository(), model = ChangesModel()
        defer { model.cancel() }
        XCTAssertTrue(GitActions.commit(repository: root.path, message: message).succeeded)
        try "changed\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try hook(root, """
        echo 'REVIEW: fixture findings'
        echo '1. Check the commit message'
        printf 'Commit? (y/N) ' > /dev/tty
        read answer < /dev/tty
        case "$answer" in y|Y|yes|YES) exit 0;; *) exit 1;; esac
        """)
        model.configure(roots: [root.path], active: true)
        try await waitUntil { !model.loading }
        model.commitMessage = message
        model.setAllChecked(true)
        model.commit()
        let review = try XCTUnwrap(model.hookReview)
        try await waitUntil { review.prompt == .yesNo && review.isPresented }
        XCTAssertTrue(review.canAnswer)
        XCTAssertTrue(review.output.contains("REVIEW: fixture findings"))

        let host = NSHostingView(rootView: HookReviewSheet(session: review))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.bounds.width, 0)
        XCTAssertGreaterThan(host.bounds.height, 0)
        if let path = ProcessInfo.processInfo.environment["ADBY_HOOK_SCREENSHOT"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: path))
        }
        // Unblock the fixture hook; the model flow itself is covered elsewhere.
        review.deny()
        try await waitUntil { !model.isPerformingAction && !model.loading }
    }

    private let message = "Fixture commit\n\nCo-authored-by: Example Bot <bot@example.com>"

    private func repository() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("adby-hook-view-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try git(root, ["init", "-q", "-b", "main"])
        try git(root, ["config", "core.hooksPath", root.appendingPathComponent(".git/hooks").path])
        try "staged\n".write(to: root.appendingPathComponent("Example.kt"), atomically: true, encoding: .utf8)
        try git(root, ["add", "."])
        return root
    }

    private func hook(_ root: URL, _ body: String) throws {
        let path = root.appendingPathComponent(".git/hooks/pre-commit")
        try ("#!/bin/sh\n" + body + "\n").write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }

    @discardableResult private func git(_ root: URL, _ args: [String]) throws -> String {
        let (code, output) = CommandRunner.run("/usr/bin/git", ["-C", root.path] + args,
                                               environment: ProcessInfo.processInfo.environment, timeout: 10)
        guard code == 0 else {
            XCTFail("Fixture Git command failed: \(args.first ?? "")")
            throw NSError(domain: "FixtureGit", code: Int(code))
        }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<900 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Hook review did not reach the expected state")
    }
}
#endif
