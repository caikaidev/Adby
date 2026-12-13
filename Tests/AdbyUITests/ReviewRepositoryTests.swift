#if os(macOS)
import XCTest
import AppKit
import SwiftUI
import Combine
import AdbyCore
@testable import Adby

final class ReviewWriteGate: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false
    private var nextWrite: (@Sendable () throws -> Void)?
    func setFailure(_ value: Bool) { lock.lock(); failing = value; lock.unlock() }
    func onNextWrite(_ action: @escaping @Sendable () throws -> Void) {
        lock.lock(); nextWrite = action; lock.unlock()
    }
    func check(_ url: URL) throws {
        guard url.lastPathComponent == "session.json" else { return }
        lock.lock()
        let fail = failing, action = nextWrite
        nextWrite = nil
        lock.unlock()
        try action?()
        if fail { throw CocoaError(.fileWriteNoPermission) }
    }
}

final class ReviewRepositoryTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AdbyReviewTests-" + UUID().uuidString)
    }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func repository(_ gate: ReviewWriteGate = ReviewWriteGate()) -> ReviewRepository {
        ReviewRepository(root: root, now: { Date(timeIntervalSince1970: 1_700_000_000) }, beforeWrite: { try gate.check($0) })
    }
    private func page(_ id: String = "page") -> DesignReview.Page {
        .init(id: id, activity: "com.example.MainActivity", package: "com.example", fragments: [],
              density: 320, screenWidth: 100, screenHeight: 200, screenshot: id + ".png",
              capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
              capture: .init(id: "capture-" + id, deviceSerial: "example-device"))
    }
    private func annotation(_ id: String) -> DesignReview.Annotation {
        .init(id: id, category: .layout, severity: .major, comment: "Example spacing",
              target: .init(kind: .region, locator: nil, bounds: .init(x: 1, y: 2, width: 20, height: 30)),
              crop: .init(x: 0, y: 0, width: 100, height: 200), createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }
    private func populate(_ repo: ReviewRepository) async throws -> ReviewWorkspaceSnapshot {
        let empty = try await repo.openProject("/example/one/app")
        return try await repo.apply(.annotation(annotation("a"), pageID: "page", newPage: page(), image: Data([1, 2, 3])),
                                    to: empty.session.id, generation: empty.generation)
    }

    func testProjectIsolationStableIdentityAndNoGlobalLatest() async throws {
        let repo = repository()
        let a = try await repo.openProject("/example/one/app")
        let b = try await repo.openProject("/example/two/app")
        XCTAssertNotEqual(a.session.projectID, b.session.projectID)
        let reopened = try await repository().openProject("/example/one/../one/app")
        XCTAssertEqual(reopened.session.projectID, a.session.projectID)
        XCTAssertEqual(reopened.session.id, a.session.id)
        let list = try await repo.list(projectPath: "/example/one/app")
        XCTAssertEqual(list.map(\.id), [a.session.id])
        do {
            _ = try await repo.open(b.session.id, projectPath: "/example/one/app")
            XCTFail("Opening another project's session must fail")
        } catch ReviewRepository.Failure.wrongProject {}
    }

    func testFixCheckoutPersistenceAndLegacyDecode() async throws {
        let repo = repository()
        let state = try await populate(repo)
        // Legacy reviews were saved before the field existed; their JSON has no key.
        var legacy = state.session
        legacy.fixCheckoutPath = nil
        let json = try JSONEncoder().encode(legacy)
        XCTAssertNil(String(data: json, encoding: .utf8)?.range(of: "fixCheckoutPath"))
        XCTAssertNil(try JSONDecoder().decode(DesignReview.Session.self, from: json).fixCheckoutPath)
        let saved = try await repo.apply(.fixCheckout("/worktrees/fix"), to: state.session.id, generation: state.generation)
        XCTAssertEqual(saved.session.fixCheckoutPath, "/worktrees/fix")
        // Survives a repository restart (disk round-trip).
        let reopenedRepo = repository()
        let reopened = try await reopenedRepo.open(state.session.id, projectPath: state.session.project)
        XCTAssertEqual(reopened.session.fixCheckoutPath, "/worktrees/fix")
        let cleared = try await reopenedRepo.apply(.fixCheckout(nil), to: reopened.session.id, generation: reopened.generation)
        XCTAssertNil(cleared.session.fixCheckoutPath)
    }

    func testSessionCacheIsBoundedAndEvictedSnapshotsStayStale() async throws {
        let repo = repository()
        let first = try await populate(repo)
        for n in 0..<20 {
            _ = try await repo.openProject("/example/project-\(n)")
            let count = await repo.cachedSessionCount
            XCTAssertLessThanOrEqual(count, ReviewRepository.maximumCachedSessions)
        }
        let reopened = try await repo.open(first.session.id, projectPath: "/example/one/app")
        XCTAssertEqual(reopened.session, first.session)
        XCTAssertFalse(reopened.canUndo)
        XCTAssertNotEqual(reopened.generation, first.generation)
        do {
            _ = try await repo.apply(.title("stale"), to: first.session.id, generation: first.generation)
            XCTFail("Eviction must not reset generation and accept an old writer")
        } catch ReviewRepository.Failure.staleSnapshot {}
        let summaries = try await repo.summaries(projectPath: "/example/one/app")
        XCTAssertEqual(summaries.first?.annotationCount, 1)
    }

    func testFailedFirstSaveDoesNotPoisonHistoryOrRetry() async throws {
        let gate = ReviewWriteGate()
        gate.setFailure(true)
        let repo = repository(gate)
        do { _ = try await repo.openProject("/example/one/app"); XCTFail("Expected injected failure") } catch {}
        gate.setFailure(false)
        let opened = try await repo.openProject("/example/one/app")
        let list = try await repo.list(projectPath: "/example/one/app")
        XCTAssertEqual(list.map(\.id), [opened.session.id])
    }

    func testFailedManifestPreservesSavedSessionAndImage() async throws {
        let gate = ReviewWriteGate(), repo = repository()
        let saved = try await populate(repo)
        let failing = repository(gate)
        let loaded = try await failing.openProject("/example/one/app")
        gate.setFailure(true)
        do {
            _ = try await failing.apply(.removePage("page"), to: loaded.session.id, generation: loaded.generation)
            XCTFail("Expected injected failure")
        } catch {}
        let reopened = try await repository().openProject("/example/one/app")
        XCTAssertEqual(reopened.session, saved.session)
        let image = try Data(contentsOf: failing.imageURL(sessionID: loaded.session.id, file: "page.png"))
        XCTAssertEqual(image, Data([1, 2, 3]))
        gate.setFailure(false)
        let retried = try await failing.apply(.removePage("page"), to: loaded.session.id, generation: loaded.generation)
        XCTAssertTrue(retried.session.pages.isEmpty)
    }

    func testStaleSavesRejectedAndSourceBackfillPreservesNewerEdits() async throws {
        let repo = repository()
        let first = try await populate(repo)
        var editedAnnotation = try XCTUnwrap(first.session.annotation("a"))
        editedAnnotation.comment = "Updated spacing"
        let edited = try await repo.apply(.annotation(editedAnnotation, pageID: "page", newPage: nil, image: nil),
                                          to: first.session.id, generation: first.generation)
        do {
            _ = try await repo.apply(.title("stale"), to: first.session.id, generation: first.generation)
            XCTFail("Stale generation must be rejected")
        } catch ReviewRepository.Failure.staleSnapshot {}
        let hit = DesignReview.SourceHit(kind: "activity", path: "app/MainActivity.kt", line: 3, preview: "class MainActivity")
        let backfill = try await repo.apply(.sources(pageID: "page", page: [hit], fragments: [],
                                                    annotationID: nil, annotation: []),
                                           to: edited.session.id, generation: edited.generation)
        XCTAssertEqual(backfill.session.annotation("a")?.comment, "Updated spacing")
        XCTAssertEqual(backfill.session.pages[0].sources, [hit])
    }

    func testFragmentNamesAreSavedWithoutSourceMatches() async throws {
        let repo = repository()
        let state = try await populate(repo)
        let updated = try await repo.apply(.sources(pageID: "page", page: [],
            fragments: ["com.example.ContainerFragment", "com.example.DetailFragment"],
            annotationID: nil, annotation: []), to: state.session.id, generation: state.generation)
        XCTAssertEqual(updated.session.pages[0].fragments,
                       ["com.example.ContainerFragment", "com.example.DetailFragment"])
    }

    private func fragmentDetails() throws -> [DesignReview.Fragment] {
        try JSONDecoder().decode([DesignReview.Fragment].self, from: Data("""
        [{"name":"com.example.HostFragment","tag":"host","depth":0,
          "viewClass":"android.widget.FrameLayout","viewIDName":"host","viewWidth":100,"viewHeight":200},
         {"name":"com.example.DetailFragment","tag":"detail","depth":1,
          "viewClass":"android.widget.FrameLayout","viewIDName":"detail","viewWidth":100,"viewHeight":180}]
        """.utf8))
    }

    func testLateFragmentDetailsSurviveEditorAndSourceUpdatesAndRestart() async throws {
        let repo = repository()
        var state = try await populate(repo)
        var edited = annotation("a")
        edited.target.locator = .init(className: "android.view.View")
        edited.target.other = .init(className: "android.view.View")
        state = try await repo.apply(.annotation(edited, pageID: "page", newPage: nil, image: nil),
                                    to: state.session.id, generation: state.generation)
        let details = try fragmentDetails()
        state = try await repo.apply(.fragments(pageID: "page", details: details,
            owners: ["a": "com.example.DetailFragment"], otherOwners: ["a": "com.example.HostFragment"]),
            to: state.session.id, generation: state.generation)
        edited.comment = "Keep newer editor text"
        state = try await repo.apply(.annotation(edited, pageID: "page", newPage: nil, image: nil),
                                    to: state.session.id, generation: state.generation)
        state = try await repo.apply(.sources(pageID: "page", page: [], fragments: ["outdated"],
            annotationID: nil, annotation: []), to: state.session.id, generation: state.generation)
        let restored = try await repository().openProject("/example/one/app")
        XCTAssertEqual(restored.session.pages[0].fragmentDetails, details)
        XCTAssertEqual(restored.session.pages[0].fragments, details.map(\.name))
        XCTAssertEqual(restored.session.annotation("a")?.comment, "Keep newer editor text")
        XCTAssertEqual(restored.session.annotation("a")?.target.locator?.fragment, "com.example.DetailFragment")
        XCTAssertEqual(restored.session.annotation("a")?.target.other?.fragment, "com.example.HostFragment")
        XCTAssertTrue(DesignReview.markdown(restored.session).contains("com.example.DetailFragment"))
    }

    func testFragmentBackfillFailureIsRetryableWithoutChangingSavedPage() async throws {
        let gate = ReviewWriteGate(), repo = repository(gate)
        let state = try await populate(repo)
        let details = try fragmentDetails()
        gate.setFailure(true)
        do {
            _ = try await repo.apply(.fragments(pageID: "page", details: details, owners: [:], otherOwners: [:]),
                                     to: state.session.id, generation: state.generation)
            XCTFail("Expected injected write failure")
        } catch {}
        let unchanged = try await repository().openProject("/example/one/app")
        XCTAssertNil(unchanged.session.pages[0].fragmentDetails)
        XCTAssertEqual(unchanged.session.annotation("a")?.comment, "Example spacing")
        gate.setFailure(false)
        let saved = try await repo.apply(.fragments(pageID: "page", details: details, owners: [:], otherOwners: [:]),
                                        to: state.session.id, generation: state.generation)
        XCTAssertEqual(saved.session.pages[0].fragmentDetails, details)
    }

    @MainActor
    func testEditorDoesNotEraseSourcesThatArriveWhileOpen() async throws {
        let repo = repository()
        _ = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        _ = await inspector.openReviewProject("/example/one/app")
        var a = annotation("a")
        a.target.locator = DesignReview.Locator(className: "android.widget.TextView")
        let updated = await inspector.applyReviewChange(.annotation(a, pageID: "page", newPage: nil, image: nil))
        XCTAssertTrue(updated)
        inspector.draft = draft(from: a, pageID: "page")
        inspector.draft?.comment = "Newer editor text"
        let hit = DesignReview.SourceHit(kind: "viewID", path: "app/layout.xml", line: 4, preview: "<TextView />")
        let backfilled = await inspector.applyReviewChange(.sources(pageID: "page", page: [], fragments: [],
                                                                    annotationID: "a", annotation: [hit]))
        XCTAssertTrue(backfilled)
        let saved = await inspector.finishReviewEditing()
        XCTAssertTrue(saved)
        XCTAssertEqual(inspector.review.annotation("a")?.comment, "Newer editor text")
        XCTAssertEqual(inspector.review.annotation("a")?.target.locator?.sources, [hit])
    }

    func testUndoKeepsStableIDsOrderAndPersistsAcrossRestart() async throws {
        let repo = repository()
        var state = try await populate(repo)
        state = try await repo.apply(.annotation(annotation("b"), pageID: "page", newPage: nil, image: nil),
                                     to: state.session.id, generation: state.generation)
        state = try await repo.apply(.deleteAnnotation("a"), to: state.session.id, generation: state.generation)
        XCTAssertEqual(state.session.annotation("b")?.number, 1)
        state = try await repo.apply(.undo, to: state.session.id, generation: state.generation)
        XCTAssertEqual(state.session.pages[0].annotations.map(\.id), ["a", "b"])
        XCTAssertEqual(state.session.pages[0].annotations.map(\.number), [1, 2])
        let reopened = try await repository().openProject("/example/one/app")
        XCTAssertEqual(reopened.session, state.session)
        XCTAssertFalse(reopened.canUndo, "Undo stack is intentionally session-local")
        state = try await repo.apply(.undo, to: state.session.id, generation: state.generation)
        XCTAssertNil(state.session.annotation("b"), "Undo addition removes its stable ID")
    }

    func testCorruptHistoryIsNotReportedAsEmpty() async throws {
        let folder = root.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not JSON".utf8).write(to: folder.appendingPathComponent("session.json"))
        do { _ = try await repository().openProject("/example/one/app"); XCTFail("Corrupt history must surface") } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["broken"])
    }

    func testLegacyProjectAssociationIsExactAndCaptureStaysUnknown() async throws {
        var legacy = DesignReview.Session(id: "legacy", project: "/example/one/app", device: "example-old")
        legacy.pages = [page()]
        legacy.pages[0].capture = nil
        try ReviewDiskStore(root: root).save(legacy, images: [:])
        let repo = repository()
        let loaded = try await repo.openProject("/example/one/app")
        XCTAssertEqual(loaded.session.id, "legacy")
        XCTAssertNotNil(loaded.session.projectID)
        XCTAssertNil(loaded.session.pages[0].capture)
        let other = try await repo.openProject("/example/two/app")
        XCTAssertNotEqual(other.session.id, loaded.session.id)
    }

    func testUnsafeAssetPathsAreRejected() throws {
        let repo = repository()
        XCTAssertThrowsError(try repo.imageURL(sessionID: "../outside", file: "page.png"))
        XCTAssertThrowsError(try repo.imageURL(sessionID: "safe", file: "../outside.png"))
    }

    func testFailedNewSessionImageWriteLeavesNoBrokenHistory() throws {
        let disk = ReviewDiskStore(root: root, beforeWrite: { url in
            if url.lastPathComponent == "page.png" { throw CocoaError(.fileWriteNoPermission) }
        })
        let session = DesignReview.Session(id: "fixture", project: "/example/app", device: "", pages: [page()])
        XCTAssertThrowsError(try disk.save(session, images: ["page.png": Data([1])]))
        XCTAssertTrue(try disk.list().isEmpty)
        try ReviewDiskStore(root: root).save(session, images: ["page.png": Data([1])])
        XCTAssertEqual(try disk.list().map(\.id), ["fixture"])
    }

    func testExplicitRelocationRetainsIdentityAndRejectsOccupiedProject() async throws {
        let repo = repository()
        let first = try await populate(repo)
        let other = try await repo.openProject("/example/two/app")
        do {
            _ = try await repo.relocate(first.session.id, generation: first.generation, to: "/example/two/app")
            XCTFail("Do not merge separately registered projects")
        } catch ReviewRepository.Failure.wrongProject {}
        let moved = try await repo.relocate(first.session.id, generation: first.generation, to: "/example/moved/app")
        let reopened = try await repository().openProject("/example/moved/app")
        XCTAssertEqual(reopened.session.id, first.session.id)
        XCTAssertEqual(reopened.session.projectID, first.session.projectID)
        XCTAssertEqual(reopened.session.project, "/example/moved/app")
        let historical = try await repo.open(moved.session.id, projectPath: "/example/moved/app")
        XCTAssertEqual(historical.session.project, "/example/moved/app")
        let untouched = try await repo.list(projectPath: "/example/two/app")
        XCTAssertEqual(untouched.map(\.id), [other.session.id])
    }

    func testConcurrentSameGenerationAcceptsExactlyOneWriter() async throws {
        let repo = repository()
        let state = try await populate(repo)
        let accepted = await withTaskGroup(of: Bool.self) { group in
            for n in 0..<8 {
                group.addTask {
                    do {
                        _ = try await repo.apply(.title("Writer \(n)"), to: state.session.id, generation: state.generation)
                        return true
                    } catch { return false }
                }
            }
            var count = 0
            for await success in group { if success { count += 1 } }
            return count
        }
        XCTAssertEqual(accepted, 1)
        let saved = try await repository().openProject("/example/one/app")
        XCTAssertTrue(saved.session.title.hasPrefix("Writer "))
        XCTAssertEqual(saved.session.annotationCount, 1)
    }

    func testFailedSessionDeletionDoesNotLeaveReplacementDraft() async throws {
        let first = try await populate(repository())
        let repo = ReviewRepository(root: root, beforeWrite: { url in
            if url.lastPathComponent == first.session.id { throw CocoaError(.fileWriteNoPermission) }
        })
        let loaded = try await repo.openProject("/example/one/app")
        do {
            _ = try await repo.deleteAndOpen(loaded.session.id, generation: loaded.generation, projectPath: loaded.session.project)
            XCTFail("Expected deletion failure")
        } catch {}
        let sessions = try await repo.list(projectPath: loaded.session.project)
        XCTAssertEqual(sessions.map(\.id), [loaded.session.id])
        XCTAssertEqual(sessions.first?.annotationCount, 1)
    }

    @MainActor
    func testOutsideDismissFailureReopensRetainedDraft() async throws {
        let gate = ReviewWriteGate(), repo = repository(gate)
        _ = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        _ = await inspector.openReviewProject("/example/one/app")
        inspector.draft = draft(from: annotation("a"), pageID: "page")
        inspector.draft?.presentation = .popover
        inspector.draft?.comment = "Keep outside click edit"
        gate.setFailure(true)
        let restored = expectation(description: "Failed transient dismissal restores editor")
        let subscription = inspector.$draft.sink { value in
            if value?.presentation == .sheet { restored.fulfill() }
        }
        inspector.dismissDraft()
        await fulfillment(of: [restored], timeout: 3)
        subscription.cancel()
        XCTAssertEqual(inspector.draft?.comment, "Keep outside click edit")
        XCTAssertEqual(inspector.review.annotation("a")?.comment, "Example spacing")
    }

    @MainActor
    func testTitleAutosaveDoesNotOverwriteInputRevertedWhileWriteIsPending() async throws {
        let gate = ReviewWriteGate(), repo = repository(gate)
        let inspector = PageInspectorModel(repository: repo)
        let opened = await inspector.openReviewProject("/example/one/app")
        XCTAssertTrue(opened)
        let entered = expectation(description: "Debounced title write started")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        gate.onNextWrite {
            entered.fulfill()
            guard release.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
        }
        inspector.setReviewTitle("Typing")
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertFalse(inspector.isReviewBusy)
        inspector.setReviewTitle("")
        let inFlight = try XCTUnwrap(inspector.reviewOperation)
        release.signal()
        _ = await inFlight.value
        XCTAssertEqual(inspector.reviewTitle, "", "Finishing a previous save must not restore text the user deleted")
        let flushed = await inspector.flushReviewTitle()
        XCTAssertTrue(flushed)
        XCTAssertEqual(inspector.review.title, "")
    }

    @MainActor
    func testTerminationWaitsForInFlightCommit() async throws {
        let gate = ReviewWriteGate(), repo = repository(gate)
        _ = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        _ = await inspector.openReviewProject("/example/one/app")
        let entered = expectation(description: "Repository reached commit")
        let release = DispatchSemaphore(value: 0)
        gate.onNextWrite {
            entered.fulfill()
            guard release.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
        }
        let save = Task { await inspector.applyReviewChange(.title("In-flight title")) }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertNotNil(inspector.reviewOperation)
        var terminated = false
        let quit = Task { let result = await inspector.prepareForTermination(); terminated = true; return result }
        await Task.yield()
        XCTAssertFalse(terminated)
        release.signal()
        let saved = await save.value, canQuit = await quit.value
        XCTAssertTrue(saved)
        XCTAssertTrue(canQuit)
        let persisted = try await repository().openProject("/example/one/app")
        XCTAssertEqual(persisted.session.title, "In-flight title")
    }

    @MainActor
    func testSessionTransitionsAndUndoUseSameSavePath() async throws {
        let repo = repository()
        let first = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        _ = await inspector.openReviewProject("/example/one/app")
        inspector.draft = draft(from: annotation("a"), pageID: "page")
        inspector.draft?.comment = ""
        let blocked = await inspector.newReview()
        XCTAssertFalse(blocked)
        XCTAssertEqual(inspector.review.id, first.session.id)
        inspector.draft?.comment = "Saved before new review"
        let created = await inspector.newReview()
        XCTAssertTrue(created)
        let secondID = inspector.review.id
        XCTAssertNotEqual(secondID, first.session.id)
        let opened = await inspector.openReview(first.session.id)
        XCTAssertTrue(opened)
        XCTAssertEqual(inspector.review.annotation("a")?.comment, "Saved before new review")
        let deleted = await inspector.applyReviewChange(.deleteAnnotation("a"))
        XCTAssertTrue(deleted)
        let undone = await inspector.undoReviewChange()
        XCTAssertTrue(undone)
        XCTAssertEqual(inspector.review.annotation("a")?.comment, "Saved before new review")
        let removed = await inspector.deleteCurrentReview()
        XCTAssertTrue(removed)
        XCTAssertEqual(inspector.review.id, secondID)
        let sessions = try await repo.list(projectPath: "/example/one/app")
        XCTAssertEqual(sessions.map(\.id), [secondID])
    }

    @MainActor
    func testInspectorLaunchStartsBlankWithoutAddingEmptyHistoryAndCanCopyAnEarlierReview() async throws {
        let repo = repository()
        let project = "/example/one/app"
        let original = try await repo.openProject(project)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 200,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        pixels.update(repeating: 255, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        var legacy = annotation("a")
        legacy.status = .verified
        legacy.agentNote = "Old status note"
        _ = try await repo.apply(.annotation(legacy, pageID: "page", newPage: page(), image: reviewFixturePNG(bitmap)),
                                 to: original.session.id, generation: original.generation)
        _ = try await repo.openProject(project, createNew: true) // Older blank records stay off the menu.
        let suite = "AdbyReviewTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(project, forKey: "adby.projectPath")
        let model = AdbyModel(reviewRepository: repo, defaults: defaults, monitorsDevices: false)
        let inspector = model.inspector
        let existing = try await repo.summaries(projectPath: project).map(\.id)
        XCTAssertFalse(model.isInspecting)
        await model.openPageInspector()
        let first = inspector.review.id
        XCTAssertTrue(model.isInspecting)
        XCTAssertTrue(model.mirrorVisible)
        XCTAssertFalse(existing.contains(first))
        XCTAssertTrue(inspector.review.pages.isEmpty)
        XCTAssertEqual(inspector.recentReviews.filter { $0.id == original.session.id }.count, 1)
        XCTAssertTrue(inspector.recentReviews.allSatisfy(\.hasContent))
        XCTAssertNil(inspector.screenshot)

        let left = await model.exitInspectMode()
        XCTAssertTrue(left)
        XCTAssertFalse(model.isInspecting)
        XCTAssertTrue(model.mirrorVisible, "Leaving inspect mode returns to the live mirror column")
        await model.openPageInspector()
        XCTAssertTrue(model.isInspecting)
        XCTAssertNotEqual(inspector.review.id, first)
        let persisted = try await repo.summaries(projectPath: project).map(\.id)
        XCTAssertEqual(persisted, existing, "Just opening Page Inspector should not create stored reviews")

        let newer = inspector.review.id
        inspector.setReviewTitle("Current walkthrough")
        let opened = await inspector.openReview(original.session.id)
        XCTAssertTrue(opened)
        XCTAssertTrue(inspector.recentReviews.contains { $0.id == newer && $0.displayTitle == "Current walkthrough" })
        XCTAssertEqual(inspector.review.annotation("a")?.status, .verified)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        await inspector.copyReviewMarkdown(to: pasteboard)
        let markdown = try XCTUnwrap(pasteboard.string(forType: .string))
        XCTAssertTrue(markdown.contains(legacy.comment))
        XCTAssertTrue(markdown.contains(".clipboard-exports/"))
        XCTAssertTrue(markdown.contains("images/ann-1.png"))
        XCTAssertFalse(markdown.contains(legacy.agentNote))
        let exports = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(".clipboard-exports"),
                                                                  includingPropertiesForKeys: nil)
        let folder = try XCTUnwrap(exports.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("images/ann-1.png").path))
        let exported = try DesignReview.decodeSession(Data(contentsOf: folder.appendingPathComponent("review.json")))
        XCTAssertEqual(exported.annotation("a")?.agentNote, legacy.agentNote)
        let returned = await inspector.openReview(newer)
        XCTAssertTrue(returned)
        XCTAssertEqual(inspector.review.title, "Current walkthrough")
    }

    @MainActor
    func testInspectorLaunchRetainsFailedDraftAndOnlyStartsOverAfterRetry() async throws {
        let gate = ReviewWriteGate(), repo = repository(gate)
        let original = try await populate(repo)
        let suite = "AdbyReviewTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AdbyModel(reviewRepository: repo, defaults: defaults, monitorsDevices: false)
        let initialized = await model.switchProject(to: original.session.project)
        XCTAssertTrue(initialized)
        let inspector = model.inspector
        inspector.draft = draft(from: try XCTUnwrap(original.session.annotation("a")), pageID: "page")
        inspector.draft?.comment = "Do not lose this edit"
        gate.setFailure(true)
        await model.openPageInspector()
        XCTAssertTrue(model.isInspecting, "A retained draft is still shown in inspect mode")
        XCTAssertEqual(inspector.review.id, original.session.id)
        XCTAssertEqual(inspector.draft?.comment, "Do not lose this edit")
        let leftWhileFailing = await model.exitInspectMode()
        XCTAssertFalse(leftWhileFailing)
        XCTAssertTrue(model.isInspecting, "Inspect mode stays open until the draft is saved")
        await model.hideMirrorPane()
        XCTAssertTrue(model.mirrorVisible, "The column stays while its draft can't be saved")

        gate.setFailure(false)
        await model.openPageInspector()
        XCTAssertNotEqual(inspector.review.id, original.session.id)
        XCTAssertNil(inspector.draft)
        let reopened = try await repo.open(original.session.id, projectPath: original.session.project)
        XCTAssertEqual(reopened.session.annotation("a")?.comment, "Do not lose this edit")
        await model.hideMirrorPane()
        XCTAssertFalse(model.isInspecting)
        XCTAssertFalse(model.mirrorVisible)
    }

    @MainActor
    func testRealProjectTransitionPreservesPreferencesAndTerminalOnFailure() async throws {
        let gate = ReviewWriteGate(), repo = repository(gate)
        _ = try await populate(repo)
        let suite = "AdbyReviewTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("/example/one/app", forKey: "adby.projectPath")
        let model = AdbyModel(reviewRepository: repo, defaults: defaults, monitorsDevices: false)
        let initialized = await model.switchProject(to: "/example/one/app")
        XCTAssertTrue(initialized)
        let inspector = model.inspector
        inspector.setReviewTitle("Pending title")
        gate.setFailure(true)
        let failed = await model.switchProject(to: "/example/two/app")
        XCTAssertFalse(failed)
        XCTAssertEqual(model.projectPath, "/example/one/app")
        XCTAssertEqual(defaults.string(forKey: "adby.projectPath"), "/example/one/app")
        XCTAssertEqual(model.terminalEnvironment()["ADBY_PROJECT_DIR"], "/example/one/app")
        XCTAssertEqual(inspector.reviewTitle, "Pending title")
        gate.setFailure(false)
        let succeeded = await model.switchProject(to: "/example/two/app")
        XCTAssertTrue(succeeded)
        XCTAssertEqual(model.terminalEnvironment()["ADBY_PROJECT_DIR"], "/example/two/app")
        XCTAssertEqual(defaults.string(forKey: "adby.projectPath"), "/example/two/app")
        XCTAssertTrue(model.inspector === inspector)
        let returned = await model.switchProject(to: "/example/one/app")
        XCTAssertTrue(returned)
        XCTAssertEqual(model.inspector.review.title, "Pending title")
    }

    @MainActor
    func testTerminationFlushesTitleAndBlocksInvalidExistingEditor() async throws {
        let repo = repository()
        _ = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        _ = await inspector.openReviewProject("/example/one/app")
        inspector.setReviewTitle("Title before quit")
        let quit = await inspector.prepareForTermination()
        XCTAssertTrue(quit)
        let stored = try await repository().openProject("/example/one/app")
        XCTAssertEqual(stored.session.title, "Title before quit")
        inspector.draft = draft(from: annotation("a"), pageID: "page")
        inspector.draft?.comment = ""
        let invalidQuit = await inspector.prepareForTermination()
        XCTAssertFalse(invalidQuit)
        XCTAssertNotNil(inspector.draft)
    }

    @MainActor
    func testEditorFailureStateRendersWithRetainedInput() async throws {
        let oldLanguage = Localization.shared.language
        Localization.shared.use(.english)
        defer { Localization.shared.use(oldLanguage) }
        let repo = repository()
        _ = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        _ = await inspector.openReviewProject("/example/one/app")
        inspector.draft = draft(from: annotation("a"), pageID: "page")
        inspector.draft?.comment = "Keep this description after a failed save."
        inspector.reviewSaveState = .failed("Example write failure. Input is retained.")
        _ = NSApplication.shared
        let view = NSHostingView(rootView: AnnotationEditor(inspector: inspector)
            .foregroundStyle(Theme.text).background(Theme.canvas).environment(\.colorScheme, .light))
        view.frame = NSRect(x: 0, y: 0, width: 448, height: 480)
        view.setFrameSize(view.fittingSize)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 400)
        XCTAssertEqual(inspector.draft?.comment, "Keep this description after a failed save.")
        if let path = ProcessInfo.processInfo.environment["ADBY_REVIEW_FIXTURE_SCREENSHOT"] {
            try reviewFixturePNG(bitmap).write(to: URL(fileURLWithPath: path))
        }
    }

    @MainActor
    func testFailedDraftSaveRetainsInputBlocksProjectSwitchAndCanRetry() async throws {
        let gate = ReviewWriteGate(), repo = repository(gate)
        _ = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        let opened = await inspector.openReviewProject("/example/one/app")
        XCTAssertTrue(opened)
        let originalID = inspector.review.id
        inspector.draft = draft(from: annotation("a"), pageID: "page")
        inspector.draft?.comment = "Retain this edit"
        gate.setFailure(true)
        let failed = await inspector.finishReviewEditing()
        XCTAssertFalse(failed)
        XCTAssertEqual(inspector.draft?.comment, "Retain this edit")
        XCTAssertEqual(inspector.review.annotation("a")?.comment, "Example spacing")
        let switched = await inspector.openReviewProject("/example/two/app")
        XCTAssertFalse(switched)
        XCTAssertEqual(inspector.review.id, originalID)
        XCTAssertEqual(inspector.projectPath, "/example/one/app")
        gate.setFailure(false)
        let retry = await inspector.finishReviewEditing()
        XCTAssertTrue(retry)
        XCTAssertNil(inspector.draft)
        XCTAssertEqual(inspector.review.annotation("a")?.comment, "Retain this edit")
    }

    @MainActor
    func testEmptyExistingDraftBlocksFinishButEscapeCancelsAndNewEmptyDismisses() async throws {
        let repo = repository()
        _ = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        _ = await inspector.openReviewProject("/example/one/app")
        inspector.draft = draft(from: annotation("a"), pageID: "page")
        inspector.draft?.comment = ""
        let invalid = await inspector.finishReviewEditing()
        XCTAssertFalse(invalid)
        XCTAssertNotNil(inspector.draft)
        inspector.cancelDraft()
        XCTAssertNil(inspector.draft)
        XCTAssertEqual(inspector.review.annotation("a")?.comment, "Example spacing")
        inspector.draft = draft(from: annotation("new"), pageID: "page", isNew: true)
        inspector.draft?.comment = ""
        let empty = await inspector.finishReviewEditing()
        XCTAssertTrue(empty)
        XCTAssertNil(inspector.draft)
        XCTAssertNil(inspector.review.annotation("new"))
    }

    @MainActor
    func testTitleFlushBeforeProjectSwitchAndMissingImageExportFailure() async throws {
        let repo = repository()
        _ = try await populate(repo)
        let inspector = PageInspectorModel(repository: repo)
        _ = await inspector.openReviewProject("/example/one/app")
        inspector.setReviewTitle("First")
        inspector.setReviewTitle("Latest title")
        let switched = await inspector.openReviewProject("/example/two/app")
        XCTAssertTrue(switched)
        let saved = try await repository().openProject("/example/one/app")
        XCTAssertEqual(saved.session.title, "Latest title")
        _ = await inspector.openReviewProject("/example/one/app")
        try FileManager.default.removeItem(at: repo.imageURL(sessionID: saved.session.id, file: "page.png"))
        let exported = await inspector.exportReview(to: root.appendingPathComponent(".exports"))
        XCTAssertNil(exported)
        XCTAssertTrue(inspector.status.contains("page.png"))
    }

    @MainActor
    private func draft(from a: DesignReview.Annotation, pageID: String, isNew: Bool = false) -> ReviewDraft {
        ReviewDraft(id: a.id, isNew: isNew, pageID: pageID, presentation: .sheet, target: a.target,
                    category: a.category, severity: a.severity, expected: a.expected, comment: a.comment,
                    focus: a.focus, actual: a.actual, status: a.status, agentNote: a.agentNote,
                    crop: a.crop, createdAt: a.createdAt, node: nil)
    }
}
#endif
