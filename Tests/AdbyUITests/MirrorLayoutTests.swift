import XCTest
@testable import Adby

final class MirrorLayoutTests: XCTestCase {
    private func frames(_ width: Double, mode: WorkspaceViewMode = .terminal, logs: Bool = true,
                        dock: LogcatDock = .bottom, mirror: Bool = true, inspecting: Bool = false,
                        mirrorWidth: Double = WorkspaceFrames.defaultMirrorWidth,
                        inspectorWidth: Double = WorkspaceFrames.defaultInspectorWidth) -> WorkspaceFrames {
        WorkspaceFrames(size: CGSize(width: width, height: 800), mode: mode, fallbackMode: .terminal,
                        showLogcat: logs, dock: dock, logFraction: 0.32, splitRatio: 0.5,
                        showMirror: mirror, inspecting: inspecting,
                        mirrorWidth: mirrorWidth, inspectorWidth: inspectorWidth)
    }

    private func assertDisjoint(_ f: WorkspaceFrames, width: Double, file: StaticString = #filePath, line: UInt = #line) {
        let bounds = CGRect(x: 0, y: 0, width: width, height: 800)
        // In the Changes view the terminal keeps its size behind the opaque
        // diff so the PTY is not resized to 1x1; it is not visible.
        let rects = (f.mode == .changes ? [f.changes] : [f.terminal, f.changes])
            + [f.logcat, f.mirror, f.mirrorDivider, f.splitDivider, f.logDivider]
            .filter { !$0.isEmpty }
        for r in rects { XCTAssertTrue(bounds.insetBy(dx: -0.001, dy: -0.001).contains(r), "\(r) outside", file: file, line: line) }
        for (i, a) in rects.enumerated() { for b in rects[(i + 1)...] {
            XCTAssertTrue(a.intersection(b).width < 0.001 || a.intersection(b).height < 0.001, "\(a) overlaps \(b)", file: file, line: line)
        } }
    }

    func testLiveMirrorSitsAtRightEdge() {
        let f = frames(1250)
        XCTAssertEqual(f.mirror.maxX, 1250)
        XCTAssertEqual(f.mirror.width, WorkspaceFrames.defaultMirrorWidth)
        XCTAssertEqual(f.mirrorScreen, f.mirror)
        XCTAssertEqual(f.inspector, .zero)
        XCTAssertEqual(f.inspectorSplit, .zero)
        XCTAssertEqual(f.mirrorDivider.maxX, f.mirror.minX)
        XCTAssertEqual(f.terminal.maxX, f.mirrorDivider.minX)
        XCTAssertEqual(f.logcat.maxX, f.mirrorDivider.minX, "Bottom Logcat stops at the mirror column")
        XCTAssertEqual(f.mirror.height, 800)
        assertDisjoint(f, width: 1250)
    }

    func testInspectModeTakesSpaceFromTheContentArea() {
        let live = frames(1600, mode: .changes), inspect = frames(1600, mode: .changes, inspecting: true)
        XCTAssertEqual(inspect.mirrorScreen.width, live.mirrorScreen.width)
        XCTAssertEqual(inspect.inspector.width, WorkspaceFrames.defaultInspectorWidth)
        XCTAssertEqual(inspect.inspectorSplit.minX, inspect.mirrorScreen.maxX)
        XCTAssertEqual(inspect.inspector.minX, inspect.inspectorSplit.maxX)
        XCTAssertEqual(inspect.inspector.maxX, 1600)
        XCTAssertLessThan(inspect.changes.width, live.changes.width)
        XCTAssertEqual(live.changes.width - inspect.changes.width,
                       WorkspaceFrames.defaultInspectorWidth + WorkspaceFrames.inspectorSplitWidth, accuracy: 0.001)
        assertDisjoint(inspect, width: 1600)
    }

    func testSplitPanesKeepTheirMinimumsWhenTight() {
        let f = frames(1500, mode: .split, logs: false, mirror: false)
        XCTAssertEqual(f.mode, .split)
        XCTAssertGreaterThanOrEqual(f.terminal.width, WorkspaceFrames.minimumSplitPaneWidth - 1)
        XCTAssertGreaterThanOrEqual(f.changes.width, WorkspaceFrames.minimumSplitPaneWidth - 1)
        XCTAssertEqual(f.splitDivider.width, WorkspaceFrames.splitDividerWidth)
        assertDisjoint(f, width: 1500)
        let crowded = frames(1500, mode: .split, logs: true, dock: .right, inspecting: true)
        assertDisjoint(crowded, width: 1500)
    }

    func testMinimumWindowStillFitsWithoutOverlap() {
        // 720 pt window minus the 44 pt rail is roughly 676 pt of content.
        for width in [676.0, 900, 1100, 1250] {
            for inspecting in [false, true] {
                for dock in LogcatDock.allCases {
                    for mode in WorkspaceViewMode.allCases {
                        let f = frames(width, mode: mode, dock: dock, inspecting: inspecting,
                                        mirrorWidth: 900, inspectorWidth: 1000)
                        assertDisjoint(f, width: width)
                        XCTAssertLessThanOrEqual(f.mirror.width, max(0, width - 6) + 0.001)
                    }
                }
            }
        }
        let f = frames(900, inspecting: true)
        XCTAssertEqual(f.inspector.width, WorkspaceFrames.inspectorWidthRange.lowerBound, accuracy: 0.001)
        XCTAssertEqual(f.mirrorScreen.width, WorkspaceFrames.mirrorWidthRange.lowerBound, accuracy: 0.001)
        XCTAssertEqual(f.terminal.width, 900 - 6 - 547, accuracy: 0.001)
    }

    func testStoredWidthsAreClamped() {
        let f = frames(2400, inspecting: true, mirrorWidth: .nan, inspectorWidth: -10)
        XCTAssertEqual(f.mirrorScreen.width, WorkspaceFrames.defaultMirrorWidth)
        XCTAssertEqual(f.inspector.width, WorkspaceFrames.inspectorWidthRange.lowerBound)
        let wide = frames(4000, mirrorWidth: 5000)
        XCTAssertEqual(wide.mirror.width, WorkspaceFrames.mirrorWidthRange.upperBound)
    }

    func testHiddenMirrorKeepsPreviousLayout() {
        let old = WorkspaceFrames(size: CGSize(width: 1213, height: 710), mode: .changes, fallbackMode: .terminal,
                                  showLogcat: true, dock: .right, logFraction: 0.32)
        let hidden = WorkspaceFrames(size: CGSize(width: 1213, height: 710), mode: .changes, fallbackMode: .terminal,
                                     showLogcat: true, dock: .right, logFraction: 0.32,
                                     showMirror: false, inspecting: true)
        XCTAssertEqual(old.terminal, hidden.terminal)
        XCTAssertEqual(old.changes, hidden.changes)
        XCTAssertEqual(old.logcat, hidden.logcat)
        XCTAssertEqual(hidden.mirror, .zero)
    }
}
