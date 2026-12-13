#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import Adby

@MainActor
final class AppSemanticTreeTests: XCTestCase {
    private let scope = "semantic-tree-tests"

    private func host<Content: View>(_ content: () -> Content, size: CGSize = CGSize(width: 420, height: 200)) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Semantic Tree Fixture"
        window.contentView = NSHostingView(rootView: content().padding(12))
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    override func setUp() async throws {
        SemanticRegistry.shared.reset(scope: scope)
    }

    override func tearDown() async throws {
        SemanticRegistry.shared.reset(scope: scope)
    }

    func testControlsAreAddressableByIdentifier() throws {
        let window = host {
            VStack(alignment: .leading, spacing: 8) {
                Button("Mirror") {}
                    .semanticControl(ControlID.mirrorToggle, role: .button, label: "Mirror", scope: scope)
                Button("Inspect") {}
                    .semanticControl(ControlID.inspect, role: .button, label: "Inspect", scope: scope)
                Toggle("Freeze", isOn: .constant(true))
                    .semanticControl(ControlID.logcatFreeze, role: .toggle, label: "Freeze", scope: scope)
            }
        }
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        let tree = AppSemanticTree.capture(scope: scope)
        XCTAssertEqual(tree.count, 1)
        XCTAssertEqual(tree.first?.title, scope)
        let elements = try XCTUnwrap(tree.first?.elements)
        XCTAssertEqual(elements.map(\.identifier),
                       [ControlID.mirrorToggle, ControlID.inspect, ControlID.logcatFreeze])
        XCTAssertEqual(elements.map(\.role), [.button, .button, .toggle])
        XCTAssertEqual(elements.map(\.label), ["Mirror", "Inspect", "Freeze"])
        XCTAssertNotNil(AppSemanticTree.element(identifier: ControlID.inspect, scope: scope))
        XCTAssertEqual(AppSemanticTree.identifiers(scope: scope).count, 3)
    }

    func testExplicitEnabledStateIsReported() {
        let window = host {
            VStack {
                Button("Start") {}
                    .semanticControl(ControlID.logcatStart, role: .button, label: "Start", enabled: false, scope: scope)
                Button("Stop") {}
                    .semanticControl(ControlID.logcatStop, role: .button, label: "Stop", enabled: true, scope: scope)
            }
        }
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(AppSemanticTree.element(identifier: ControlID.logcatStart, scope: scope)?.enabled, false)
        XCTAssertEqual(AppSemanticTree.element(identifier: ControlID.logcatStop, scope: scope)?.enabled, true)
        XCTAssertNil(AppSemanticTree.element(identifier: ControlID.inspect, scope: scope)?.enabled)
    }

    func testScopesAreIsolated() {
        let first = host {
            Button("Mirror") {}
                .semanticControl(ControlID.mirrorToggle, role: .button, label: "Mirror", scope: scope)
        }
        let second = host {
            Button("Inspect") {}
                .semanticControl(ControlID.inspect, role: .button, label: "Inspect", scope: scope + "-other")
        }
        defer {
            first.close(); second.close()
            SemanticRegistry.shared.reset(scope: scope + "-other")
        }
        first.contentView?.layoutSubtreeIfNeeded()
        second.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(AppSemanticTree.identifiers(scope: scope), [ControlID.mirrorToggle])
        XCTAssertEqual(AppSemanticTree.identifiers(scope: scope + "-other"), [ControlID.inspect])
        XCTAssertEqual(AppSemanticTree.identifiers().count, 2)
    }

    func testRepeatedCaptureIsStable() {
        let window = host {
            VStack {
                Button("Mirror") {}
                    .semanticControl(ControlID.mirrorToggle, role: .button, label: "Mirror", scope: scope)
            }
        }
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(AppSemanticTree.capture(scope: scope), AppSemanticTree.capture(scope: scope))
    }
}
#endif
