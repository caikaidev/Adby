import XCTest
@testable import AdbyCore

final class ReviewWorkspaceTests: XCTestCase {
    func testLegacySchemaHasUnknownCaptureAndProjectIdentity() throws {
        let json = """
        {"schema":"android-design-review/1","id":"s","title":"","project":"/example/app",
        "device":"example-device","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z",
        "pages":[{"id":"p","activity":"com.example.MainActivity","package":"com.example",
        "fragments":[],"density":320,"screenWidth":100,"screenHeight":200,"screenshot":"p.png",
        "layoutSource":"uiautomator","capturedAt":"2026-01-01T00:00:00Z","sources":[],"annotations":[]}]}
        """
        let session = try DesignReview.decodeSession(Data(json.utf8))
        XCTAssertNil(session.projectID)
        XCTAssertNil(session.pages[0].capture)
        XCTAssertNil(session.pages[0].fragmentDetails)
        XCTAssertEqual(session.pages[0].capturedAt, Date(timeIntervalSince1970: 1767225600))
        XCTAssertEqual(try DesignReview.decodeSession(DesignReview.encoder().encode(session)), session)
    }

    func testMultipleDevicesAndIntervalsRoundTripWithoutChangingSchema() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var session = DesignReview.Session(project: "/example/app", device: "", projectID: "project")
        session.pages = (1...2).map { n in
            DesignReview.Page(id: "p\(n)", activity: nil, package: "com.example", fragments: [],
                              density: 320, screenWidth: 100, screenHeight: 200, screenshot: "p\(n).png",
                              capture: ReviewCapture(id: "capture\(n)", deviceSerial: "example-\(n)",
                                  screenshot: .init(startedAt: start, finishedAt: start.addingTimeInterval(1))))
        }
        let decoded = try DesignReview.decodeSession(DesignReview.encoder().encode(session))
        XCTAssertEqual(decoded.schema, "android-design-review/1")
        XCTAssertEqual(decoded.projectID, "project")
        XCTAssertEqual(decoded.pages.map { $0.capture?.deviceSerial }, ["example-1", "example-2"])
        XCTAssertEqual(decoded.pages[0].capture?.screenshot?.startedAt, start)
        XCTAssertNil(decoded.pages[0].capture?.layout)
    }

    func testProjectPathsNormalizeWithoutMergingEqualNames() {
        XCTAssertEqual(ReviewProject.normalizedPath("/example/a/../a/app"), "/example/a/app")
        XCTAssertNotEqual(ReviewProject.normalizedPath("/example/a/app"), ReviewProject.normalizedPath("/example/b/app"))
        XCTAssertEqual(ReviewProject.normalizedPath(""), "")
    }
}
