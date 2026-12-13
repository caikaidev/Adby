import XCTest
@testable import AdbyCore

final class ReviewAgentPromptTests: XCTestCase {
    private func candidate(_ number: Int, bytes: Int, _ status: DesignReview.Status) -> ReviewAgentPrompt.ImageCandidate {
        ReviewAgentPrompt.ImageCandidate(number: number, name: "ann-\(number).png",
                                         png: Data(repeating: 0, count: bytes), status: status)
    }

    func testPendingImagesComeFirst() {
        let candidates = [
            candidate(1, bytes: 10, .verified),
            candidate(2, bytes: 10, .pending),
            candidate(3, bytes: 10, .fixed),
            candidate(4, bytes: 10, .pending)
        ]
        let package = ReviewAgentPrompt.package(markdown: "md", candidates: candidates)
        XCTAssertEqual(package.images.map(\.number), [2, 4, 3, 1])
        XCTAssertEqual(package.skippedImageCount, 0, "the default budget fits four small images")
    }

    func testCountAndByteBudget() {
        let candidates = [
            candidate(1, bytes: 100, .pending),
            candidate(2, bytes: 100, .pending),
            candidate(3, bytes: 100, .pending)
        ]
        let byCount = ReviewAgentPrompt.package(
            markdown: "md", candidates: candidates,
            options: .init(maxImages: 2, maxImageBytes: 10_000)
        )
        XCTAssertEqual(byCount.images.map(\.number), [1, 2])
        XCTAssertEqual(byCount.skippedImageCount, 1)

        let byBytes = ReviewAgentPrompt.package(
            markdown: "md", candidates: candidates,
            options: .init(maxImages: 6, maxImageBytes: 150)
        )
        XCTAssertEqual(byBytes.images.map(\.number), [1], "the second image would exceed the byte budget")
        XCTAssertEqual(byBytes.skippedImageCount, 2)
    }

    func testImagesDisabled() {
        let package = ReviewAgentPrompt.package(
            markdown: "md",
            candidates: [candidate(1, bytes: 10, .pending)],
            options: .init(includeImages: false)
        )
        XCTAssertTrue(package.images.isEmpty)
        XCTAssertEqual(package.skippedImageCount, 1)
        let text = ReviewAgentPrompt.composerText(package)
        XCTAssertTrue(text.hasPrefix("All 1 annotation images are in images/"), text)
        XCTAssertTrue(text.hasSuffix("md"))
    }

    func testComposerTextMentionsSkippedImages() {
        let package = ReviewAgentPrompt.package(
            markdown: "# Review",
            candidates: [candidate(1, bytes: 10, .pending), candidate(2, bytes: 10, .pending)],
            options: .init(maxImages: 1)
        )
        let text = ReviewAgentPrompt.composerText(package)
        XCTAssertTrue(text.contains("# Review"))
        XCTAssertTrue(text.contains("1 more"), text)
    }

    func testSingleAnnotationSession() throws {
        let annotation = DesignReview.Annotation(
            id: "A2", category: .typography, severity: .major, comment: "Too small",
            expected: "14sp", focus: "textSize",
            target: .init(kind: .region, locator: nil, bounds: .init(x: 0, y: 0, width: 10, height: 10)),
            crop: .init(x: 0, y: 0, width: 10, height: 10)
        )
        var page1 = DesignReview.Page(id: "P1", activity: "A", package: nil, fragments: [],
                                      density: 480, screenWidth: 1080, screenHeight: 2340, screenshot: "P1.png")
        page1.annotations = [annotation]
        var page2 = DesignReview.Page(id: "P2", activity: "B", package: nil, fragments: [],
                                      density: 480, screenWidth: 1080, screenHeight: 2340, screenshot: "P2.png")
        page2.annotations = []
        var session = DesignReview.Session(id: "S1", project: "/tmp/demo", device: "emulator-5554")
        session.pages = [page1, page2]
        session.renumber()
        XCTAssertEqual(session.annotation("A2")?.number, 1)

        let scoped = ReviewAgentPrompt.singleAnnotationSession(session, annotationID: "A2")
        XCTAssertEqual(scoped?.pages.count, 1)
        XCTAssertEqual(scoped?.pages.first?.id, "P1")
        XCTAssertEqual(scoped?.pages.first?.annotations.map(\.id), ["A2"])
        XCTAssertEqual(scoped?.annotation("A2")?.number, 1, "the original session-wide number is preserved")
        XCTAssertNil(ReviewAgentPrompt.singleAnnotationSession(session, annotationID: "missing"))
    }
}
