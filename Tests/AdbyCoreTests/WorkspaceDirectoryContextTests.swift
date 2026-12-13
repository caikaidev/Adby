import XCTest
@testable import AdbyCore

final class WorkspaceDirectoryContextTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func directory(_ path: String) throws -> String {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    func testProjectOnlyWhenTabsStayInsideProject() throws {
        let project = try directory("Project")
        let app = try directory("Project/app")
        let source = try directory("Project/app/src")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [.init(number: 1, path: project), .init(number: 2, path: app), .init(number: 3, path: source)]
        )

        XCTAssertEqual(context.choices.map(\.origin), [.project])
        XCTAssertEqual(context.choices[0].path, project)
        XCTAssertFalse(context.isAmbiguous)
        XCTAssertEqual(context.defaultChoice?.id, context.choices[0].id)
    }

    func testExternalTabsAreDeduplicatedAndCollapsedToTheirAncestor() throws {
        let project = try directory("Project")
        let first = try directory("Other")
        let second = try directory("Other/app/src")
        let nested = try directory("Other/app")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [
                .init(number: 1, path: first),
                .init(number: 2, path: second),
                .init(number: 3, path: nested),
                .init(number: 4, path: first + "/")
            ]
        )

        XCTAssertEqual(context.choices.map(\.path), [project, first])
        XCTAssertEqual(context.choices.map(\.origin), [.project, .terminal])
        XCTAssertEqual(context.choices[1].tabNumber, 1)
        XCTAssertTrue(context.isAmbiguous)
    }

    func testTwoExternalRepositoriesRemainSeparate() throws {
        let project = try directory("Project")
        let chat = try directory("Chat")
        let shop = try directory("Shop")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [.init(number: 1, path: chat), .init(number: 2, path: shop)]
        )

        XCTAssertEqual(context.choices.map(\.path), [project, chat, shop])
        XCTAssertEqual(context.choices.map(\.tabNumber), [nil, 1, 2])
    }

    func testAgentSessionsAreChoicesButDoNotSteerDefault() throws {
        let project = try directory("Project")
        let other = try directory("Other")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [.init(number: 2, path: other)],
            agentSessionPaths: [other]
        )

        XCTAssertEqual(context.choices.map(\.origin), [.project, .terminal])
        XCTAssertEqual(context.defaultChoice?.id, context.choices[0].id)

        let agentOnly = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [],
            agentSessionPaths: [other]
        )
        XCTAssertEqual(agentOnly.choices.map(\.origin), [.project, .agent])
        XCTAssertEqual(agentOnly.defaultChoice?.id, agentOnly.choices[0].id)
    }

    func testRememberedCheckoutSteersDefaultOverPreferredAndProject() throws {
        let project = try directory("Project")
        let active = try directory("Active")
        let remembered = try directory("Remembered")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [.init(number: 1, path: active)],
            agentSessionPaths: [active],
            preferredPath: active,
            rememberedPath: remembered
        )

        XCTAssertEqual(context.choices.map(\.origin), [.project, .terminal, .remembered])
        XCTAssertEqual(context.defaultChoice?.origin, .remembered)
        XCTAssertEqual(context.defaultChoice?.path, remembered)
    }

    func testRememberedInsideExistingChoiceSelectsThatChoice() throws {
        let project = try directory("Project")
        let other = try directory("Other")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [.init(number: 2, path: other)],
            rememberedPath: other + "/app/src"
        )

        XCTAssertEqual(context.choices.map(\.origin), [.project, .terminal])
        XCTAssertEqual(context.defaultChoice?.id, context.choices[1].id)
    }

    func testRememberedInsideProjectSelectsProjectChoice() throws {
        let project = try directory("Project")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [],
            rememberedPath: project + "/app"
        )

        XCTAssertEqual(context.choices.map(\.origin), [.project])
        XCTAssertEqual(context.defaultChoice?.origin, .project)
    }

    func testPreferredTerminalSteersDefaultWhenNothingRemembered() throws {
        let project = try directory("Project")
        let active = try directory("Active")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [.init(number: 1, path: active)],
            preferredPath: active
        )

        XCTAssertEqual(context.defaultChoice?.origin, .terminal)
    }

    func testAgentInsideProjectCollapsesAndEmptyPathsAreIgnored() throws {
        let project = try directory("Project")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [.init(number: 1, path: ""), .init(number: 2, path: "   ")],
            agentSessionPaths: [project + "/app/src"]
        )

        XCTAssertEqual(context.choices.count, 1)
        XCTAssertEqual(context.choices[0].origin, .project)
        XCTAssertEqual(context.defaultChoice?.id, context.choices[0].id)
    }

    func testMissingProjectStillReturnsExternalTerminalChoices() throws {
        let other = try directory("Other")

        let context = WorkspaceDirectoryResolver.context(
            projectPath: "",
            terminals: [.init(number: 1, path: other)]
        )

        XCTAssertEqual(context.choices.map(\.origin), [.terminal])
        XCTAssertEqual(context.defaultChoice?.path, other)
    }

    func testCanonicalPathsResolveTrailingSlashesAndSymlinks() throws {
        let project = try directory("Project")
        let link = root.appendingPathComponent("ProjectLink")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: project))

        let context = WorkspaceDirectoryResolver.context(
            projectPath: project,
            terminals: [.init(number: 1, path: link.path + "/")]
        )

        XCTAssertEqual(context.choices.count, 1)
        XCTAssertEqual(context.choices[0].path, project)
    }

    func testProjectRootLocatorWalksUpToGradleRoot() throws {
        let gradleRoot = try directory("Repo")
        let nested = try directory("Repo/app/src/main/java")
        try "".write(to: URL(fileURLWithPath: gradleRoot).appendingPathComponent("settings.gradle.kts"),
                      atomically: true, encoding: .utf8)

        XCTAssertEqual(AndroidProjectRootLocator.nearest(from: nested), gradleRoot)
        XCTAssertEqual(AndroidProjectRootLocator.nearest(from: gradleRoot), gradleRoot)

        let loose = try directory("Loose")
        XCTAssertEqual(AndroidProjectRootLocator.nearest(from: loose), loose)
    }
}
