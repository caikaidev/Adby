#if os(macOS)
import XCTest
@testable import Adby

@MainActor
final class SemanticIdentityTests: XCTestCase {
    func testIdentifiersAreUniqueAndNamespaced() {
        XCTAssertEqual(Set(ControlID.all).count, ControlID.all.count, "Duplicate control identifiers")
        for id in ControlID.all {
            XCTAssertFalse(id.isEmpty)
            XCTAssertEqual(id.first, id.first?.lowercased().first, "\(id) must start lowercase")
            XCTAssertTrue(id.contains("."), "\(id) must be dot-namespaced")
            XCTAssertFalse(id.hasPrefix(".") || id.hasSuffix("."), "\(id) has an empty segment")
            XCTAssertFalse(id.contains(" "), "\(id) must not embed a label")
            XCTAssertTrue(id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") },
                          "\(id) may only contain ASCII letters, digits, dots and hyphens")
        }
    }

    func testDocumentedListCoversEveryConstant() {
        XCTAssertEqual(ControlID.all.count, 17)
        XCTAssertTrue(ControlID.all.contains(ControlID.mirrorToggle))
        XCTAssertTrue(ControlID.all.contains(ControlID.inspect))
        XCTAssertTrue(ControlID.all.contains(ControlID.logcatFreeze))
    }
}
#endif
