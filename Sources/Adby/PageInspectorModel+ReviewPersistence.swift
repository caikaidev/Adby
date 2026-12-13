#if os(macOS)
import Foundation
import AdbyCore

extension PageInspectorModel {
    enum ReviewOperationKind { case interactive, title, evidence, meta }

    /// Serialize UI operations too: a second editor/transition waits for the first commit.
    @discardableResult
    func performReviewOperation(kind: ReviewOperationKind = .interactive,
                                _ operation: @escaping @MainActor () async throws -> ReviewWorkspaceSnapshot) async -> Bool {
        while let pending = reviewOperation { _ = await pending.value }
        let previousSaveState = reviewSaveState
        let titleRevision = reviewTitleEditRevision
        let titleWasClean = reviewTitle == review.title
        if kind == .interactive {
            isReviewBusy = true
            reviewSaveState = .saving
        }
        let task = Task { @MainActor in
            defer {
                if kind == .interactive { isReviewBusy = false }
                reviewOperation = nil
            }
            do {
                let snapshot = try await operation()
                if snapshot.generation != reviewSnapshot.generation {
                    if snapshot.session.id != review.id { reviewImageCache.removeAll() }
                    reviewSnapshot = snapshot
                    if titleWasClean, titleRevision == reviewTitleEditRevision,
                       reviewTitle != snapshot.session.title { reviewTitle = snapshot.session.title }
                    if !reviewReady { reviewReady = true }
                    if kind != .evidence {
                        do {
                            let summaries = try await reviewRepository.summaries(projectPath: review.project).filter(\.hasContent)
                            if recentReviews != summaries { recentReviews = summaries }
                        } catch { status = L("Unable to read design review history: %@", error.localizedDescription) }
                    }
                }
                if kind != .evidence {
                    let next: ReviewSaveState
                    if draft != nil, case .failed = previousSaveState { next = previousSaveState }
                    else { next = draft == nil && reviewTitle == review.title ? .saved : .pending }
                    if reviewSaveState != next { reviewSaveState = next }
                }
                return true
            } catch {
                reviewSaveState = .failed(error.localizedDescription)
                status = L("Failed to save the design review: %@", error.localizedDescription)
                DiagnosticLog.shared.error("review", status)
                return false
            }
        }
        reviewOperation = task
        return await task.value
    }

    @discardableResult
    func applyReviewChange(_ change: ReviewRepository.Change) async -> Bool {
        let id = review.id
        let kind: ReviewOperationKind
        switch change {
        case .title: kind = .title
        case .fixCheckout: kind = .meta
        case .sources, .fragments: kind = .evidence
        default: kind = .interactive
        }
        return await performReviewOperation(kind: kind) {
            guard self.reviewReady, self.review.id == id else { throw ReviewRepository.Failure.staleSnapshot }
            return try await self.reviewRepository.apply(change, to: id, generation: self.reviewSnapshot.generation)
        }
    }

    func setReviewTitle(_ title: String) {
        guard title != reviewTitle else { return }
        reviewTitleEditRevision &+= 1
        reviewTitle = title
        if reviewSaveState != .pending { reviewSaveState = .pending }
        titleSaveTask?.cancel()
        titleSaveTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            _ = await flushReviewTitle()
        }
    }

    @discardableResult
    func flushReviewTitle() async -> Bool {
        titleSaveTask?.cancel()
        titleSaveTask = nil
        while let pending = reviewOperation { if !(await pending.value) { return false } }
        guard reviewReady else { return false }
        guard reviewTitle != review.title else { return true }
        return await applyReviewChange(.title(reviewTitle))
    }

    /// Remembers which checkout a review was last sent to fix in, so the next
    /// send preselects it. Fire-and-forget: a failed write only loses the
    /// preselection, never the send.
    @discardableResult
    func rememberFixCheckout(_ path: String?) async -> Bool {
        guard review.fixCheckoutPath != path else { return true }
        return await applyReviewChange(.fixCheckout(path))
    }

    /// Every user transition, export and termination crosses this same seam.
    @discardableResult
    func finishReviewEditing() async -> Bool {
        guard await flushReviewTitle() else { return false }
        guard let draft else { return true }
        if draft.isNew && !draftHasContent {
            self.draft = nil
            reviewSaveState = .saved
            return true
        }
        guard draftHasContent else {
            status = L("An expected value or description is required")
            reviewSaveState = .failed(status)
            return false
        }
        return await commitDraft()
    }

    @discardableResult
    func openReviewProject(_ path: String) async -> Bool {
        if !reviewReady { initialReviewProjectPath = path }
        if reviewReady, !(await finishReviewEditing()) { return false }
        let path = ReviewProject.normalizedPath(path)
        let success = await performReviewOperation { try await self.reviewRepository.openProject(path) }
        if success {
            reviewTitle = review.title
            clearReviewCapture(project: path)
        }
        return success
    }

    func prepareForTermination() async -> Bool {
        while let pending = reviewOperation { _ = await pending.value }
        // An initialization error cannot lose edits, and must not trap the user in the app.
        if !reviewReady && draft == nil && reviewTitle.isEmpty { return true }
        return await finishReviewEditing()
    }

    func relocateReviewProject(to path: String) async -> Bool {
        guard await finishReviewEditing() else { return false }
        let success = await performReviewOperation {
            try await self.reviewRepository.relocate(self.review.id, generation: self.reviewSnapshot.generation, to: path)
        }
        if success { clearReviewCapture(project: review.project) }
        return success
    }

    func startInspectorReview(projectPath: String) async -> Bool {
        let path = ReviewProject.normalizedPath(projectPath)
        if !reviewReady, !(await openReviewProject(path)) { return false }
        guard await finishReviewEditing(), review.project == path,
              await performReviewOperation({ try await self.reviewRepository.startDraft(projectPath: path) }) else { return false }
        reviewTitle = review.title
        clearReviewCapture(project: path)
        status = L("Click Capture Page to read the page currently shown on the device")
        return true
    }

    @discardableResult
    func newReview() async -> Bool {
        guard await finishReviewEditing() else { return false }
        let path = review.project
        guard await performReviewOperation({ try await self.reviewRepository.openProject(path, createNew: true) }) else { return false }
        reviewTitle = review.title
        currentPageID = nil
        focusedAnnotationID = nil
        pendingSourceAnnotation = nil
        reviewContextEpoch += 1
        status = L("Created a new design review; reopen earlier ones from Review History")
        return true
    }

    @discardableResult
    func openReview(_ id: String) async -> Bool {
        guard id != review.id else { return true }
        guard await finishReviewEditing() else { return false }
        let path = review.project
        guard await performReviewOperation({ try await self.reviewRepository.open(id, projectPath: path) }) else { return false }
        reviewTitle = review.title
        clearReviewCapture(project: path)
        status = L("Opened design review: %@", review.displayTitle)
        return true
    }

    @discardableResult
    func deleteCurrentReview() async -> Bool {
        guard await finishReviewEditing() else { return false }
        let id = review.id, generation = reviewSnapshot.generation, path = review.project
        guard await performReviewOperation({
            try await self.reviewRepository.deleteAndOpen(id, generation: generation, projectPath: path)
        }) else { return false }
        reviewTitle = review.title
        currentPageID = nil
        focusedAnnotationID = nil
        pendingSourceAnnotation = nil
        reviewContextEpoch += 1
        return true
    }

    @discardableResult
    func undoReviewChange() async -> Bool {
        guard await finishReviewEditing() else { return false }
        return await applyReviewChange(.undo)
    }
}
#endif
