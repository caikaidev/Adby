#if os(macOS)
import XCTest
import AdbyCore
@testable import Adby

@MainActor
final class PageInspectorDiffTests: XCTestCase {
    private func snapshot(backend: String, pageKind: PageInspection.PageKind) -> PageInspection.Snapshot {
        PageInspection.Snapshot(windows: [], pageKind: pageKind, backend: backend)
    }

    func testComparableCapturesProduceAComparison() {
        let prior = snapshot(backend: "JDWP View tree", pageKind: .xml)
        let captured = snapshot(backend: "JDWP View tree", pageKind: .xml)
        XCTAssertNotNil(PageInspectorModel.diff(from: prior, to: captured))
    }

    func testBackendOrPageKindSwitchIsNotCompared() {
        let prior = snapshot(backend: "JDWP View tree", pageKind: .xml)
        XCTAssertNil(PageInspectorModel.diff(from: prior, to: snapshot(backend: "uiautomator dump", pageKind: .xml)))
        XCTAssertNil(PageInspectorModel.diff(from: prior, to: snapshot(backend: "JDWP View tree", pageKind: .composeSemantics)))
    }

    func testFirstCaptureHasNoComparison() {
        XCTAssertNil(PageInspectorModel.diff(from: nil, to: snapshot(backend: "JDWP View tree", pageKind: .xml)))
    }
}
#endif
