import XCTest
@testable import Adby
import AdbyCore

final class DriveEntrypointTests: XCTestCase {
    func testNoArgumentsStartsTheGUI() {
        XCTAssertEqual(DriveEntrypoint.decision(from: ["/Applications/Adby.app/Contents/MacOS/Adby"]), .gui)
    }

    func testSystemInjectedArgumentsStartTheGUI() {
        XCTAssertEqual(DriveEntrypoint.decision(from: ["Adby", "-NSDocumentRevisionsDebugMode", "YES"]), .gui)
    }

    func testKnownVerbIsParsedWithoutStartingTheGUI() throws {
        guard case .cli(.success(let command)) = DriveEntrypoint.decision(from: ["Adby", "open", "/tmp", "--page", "changes"]) else {
            return XCTFail("Expected a parsed open command")
        }
        guard case .open(let open) = command else { return XCTFail("Expected open") }
        XCTAssertEqual(open.page, .changes)
        XCTAssertEqual(open.target, "/tmp")
    }

    func testMistypedSubcommandIsUsageNotAGUI() {
        guard case .cli(.failure(let error)) = DriveEntrypoint.decision(from: ["Adby", "opne", "/tmp"]) else {
            return XCTFail("A mistyped verb must not launch the app")
        }
        guard case DriveCLIError.usage = error else { return XCTFail("\(error)") }
    }

    func testParseFailureSurfacesAsCLIError() {
        guard case .cli(.failure(let error)) = DriveEntrypoint.decision(from: ["Adby", "open", "/tmp", "--page", "nope"]) else {
            return XCTFail("Expected a parse failure")
        }
        guard case DriveCLIError.badRequest = error else { return XCTFail("\(error)") }
    }
}
