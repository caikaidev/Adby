#if os(macOS)
import AppKit
import Foundation
import AdbyCore

/// Editable copy of one annotation; committed to the review on save.
struct ReviewDraft: Identifiable {
    enum Presentation { case popover, sheet }
    let id: String
    let isNew: Bool
    /// nil while the current capture is not yet a review page.
    var pageID: String?
    var presentation: Presentation
    var target: DesignReview.Target
    var category: DesignReview.Category
    var severity: DesignReview.Severity
    var expected: String
    var comment: String
    var focus: String?
    var actual: [DesignReview.Property]
    var status: DesignReview.Status
    var agentNote: String
    var crop: PageInspection.Rect
    var createdAt: Date
    /// The live view a new node annotation was made on; used to fill in source hits.
    weak var node: PageInspection.Node?

    var focusProperty: DesignReview.Property? { focus.flatMap { key in actual.first { $0.key == key } } }
}

extension PageInspectorModel {
    // MARK: Annotate mode

    func toggleAnnotating() {
        Task { @MainActor in
            guard await finishReviewEditing() else { return }
            annotating.toggle()
            status = annotating ? L("Annotation mode: click a view to annotate it, or drag on the screenshot to select an area without views; press A again to exit")
                : L("Exited annotation mode · %@ annotations in the current design review", review.annotationCount)
        }
    }

    /// In inspect mode, plain `A` toggles annotate mode and Esc leaves inspect mode,
    /// unless a text field or terminal has focus.
    func startKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.inspectModeActive, let window = event.window,
                  window.attachedSheet == nil, window.sheetParent == nil, NSApp.modalWindow == nil,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  !(window.firstResponder is NSText), !EmbeddedTerminalController.isTerminal(window.firstResponder),
                  self.draft == nil else { return event }
            if event.keyCode == 53 {
                self.onExitInspectMode?()
                return nil
            }
            guard event.charactersIgnoringModifiers?.lowercased() == "a", self.screenshot != nil else { return event }
            self.toggleAnnotating()
            return nil
        }
    }

    func stopKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: Drafts

    static func defaultCategory(for focus: String?) -> DesignReview.Category {
        switch focus {
        case "textSize": return .typography
        case "textColor", "background", "pickedColor": return .color
        case "drawable": return .image
        case "text", "contentDescription": return .copy
        case nil: return .other
        default: return .layout
        }
    }

    private func resourceNames(_ argb: UInt32?) -> [String] {
        guard let argb else { return [] }
        return PageInspection.groupColorMatches(colorMatches(for: argb)).map(\.displayName)
    }

    func actualProperties(of node: Node) -> [DesignReview.Property] {
        var result = DesignReview.actualProperties(of: node, density: density,
                                                   textColorResources: resourceNames(node.textColor),
                                                   backgroundResources: resourceNames(node.backgroundColor))
        if let picked {
            let names = PageInspection.groupColorMatches(colorMatches).prefix(3).map(\.displayName)
            result.append(.init(key: "pickedColor", label: L("Picked Color"),
                                value: (names.isEmpty ? picked.hex : L("%@ (≈ %@)", picked.hex, names.joined(separator: L(", "))))
                                    + " @ \(picked.x),\(picked.y) px"))
        }
        if let drawable = drawableProperty(for: node) { result.append(drawable) }
        return result
    }

    /// The image lookup finishes after the editor may already be open; add its result then.
    func backfillDraftDrawables(for node: Node) {
        guard var d = draft, d.isNew, d.node === node, !d.actual.contains(where: { $0.key == "drawable" }),
              let property = drawableProperty(for: node) else { return }
        d.actual.append(property)
        draft = d
    }

    private var screenSize: (Int, Int) { (Int(pixelSize.width), Int(pixelSize.height)) }

    private func newDraft(target: DesignReview.Target, focus: String?, actual: [DesignReview.Property], node: Node?) -> ReviewDraft {
        let (w, h) = screenSize
        return ReviewDraft(id: UUID().uuidString, isNew: true, pageID: currentPageID, presentation: .popover, target: target,
                           category: Self.defaultCategory(for: focus), severity: .major, expected: "", comment: "",
                           focus: focus, actual: actual, status: .pending, agentNote: "",
                           crop: DesignReview.cropRect(for: target.screenshotBounds, screenWidth: w, screenHeight: h),
                           createdAt: Date(), node: node)
    }

    private func sourceHits(for node: Node) -> [DesignReview.SourceHit] {
        guard node === selected else { return [] }
        return sources.filter { $0.term.kind == .viewID || $0.term.kind == .text }.flatMap { group in
            group.matches.prefix(5).map {
                DesignReview.SourceHit(kind: group.term.kind.rawValue, path: relativePath($0.path), line: $0.line, preview: $0.preview)
            }
        }
    }

    private func locator(for node: Node) -> DesignReview.Locator {
        DesignReview.Locator(node: node, fragment: PageInspection.owningFragment(of: node, in: fragments)?.name,
                             sources: sourceHits(for: node))
    }

    private func beginReviewDraft(_ action: @escaping @MainActor () -> Void) {
        let epoch = reviewContextEpoch
        Task { @MainActor in
            guard !isCapturing, await finishReviewEditing(), epoch == reviewContextEpoch else { return }
            action()
        }
    }

    func beginAnnotation(node: Node, focus: String?) {
        beginReviewDraft { [self] in
            guard screenshot != nil, let bounds = displayBounds(of: node) else { return }
            if selected !== node { selected = node }
            let kind = displayBoundsKind(for: node)
            let target = DesignReview.Target(kind: .node, locator: locator(for: node), bounds: bounds,
                                             boundsKind: kind,
                                             boundsCompleteness: boundsCompleteness(for: node),
                                             captureID: currentCaptureID, coordinateSpace: snapshot?.coordinateSpace)
            var actual = actualProperties(of: node)
            if bounds != node.bounds {
                actual = actual.map { property in
                    switch property.key {
                    case "size":
                        var p = property
                        p.value = L("%@ × %@ dp (%@ × %@ px)", dp(bounds.width), dp(bounds.height), bounds.width, bounds.height)
                        return p
                    case "position":
                        var p = property
                        p.value = L("x %@ dp, y %@ dp", dp(bounds.x), dp(bounds.y))
                        return p
                    default: return property
                    }
                }
            }
            actual.insert(.init(key: "boundsSource", label: L("Bounds Source"),
                                 value: "\(boundsLabel(for: kind)) · \(boundsCompletenessLabel(for: node))"), at: 0)
            draft = newDraft(target: target, focus: focus, actual: actual, node: node)
            if focus == nil, node.isImageView { draft?.category = .image }
        }
    }

    func beginRegionAnnotation(_ region: PageInspection.Rect) {
        beginReviewDraft { [self] in
            guard screenshot != nil, region.width >= 4, region.height >= 4 else { return }
            let nodes = visibleNodes
            let logicalRegion = coordinateTransform.displayRect(region)
            let container = DesignReview.container(of: logicalRegion, in: nodes)
            let target = DesignReview.Target(kind: .region,
                                             locator: container.map { DesignReview.Locator(node: $0, fragment: PageInspection.owningFragment(of: $0, in: fragments)?.name) },
                                             bounds: region, regionTexts: DesignReview.texts(in: logicalRegion, nodes: nodes),
                                             boundsKind: .manual, boundsCompleteness: .full,
                                             captureID: currentCaptureID)
            let (w, h) = screenSize
            var actual = [DesignReview.Property(key: "boundsSource", label: L("Bounds Source"),
                                                value: "\(L("Manual measurement")) · \(L("Full layout bounds"))"),
                          DesignReview.Property(key: "region", label: L("Region"),
                                                value: L("x %@ y %@ dp, %@ × %@ dp (%@ × %@ px)", dp(logicalRegion.x), dp(logicalRegion.y),
                                                         dp(logicalRegion.width), dp(logicalRegion.height), logicalRegion.width, logicalRegion.height))]
            if w > 0, h > 0, let c = color(atX: region.x + region.width / 2, y: region.y + region.height / 2) {
                actual.append(.init(key: "centerColor", label: L("Center Color"), value: c.hex))
            }
            draft = newDraft(target: target, focus: nil, actual: actual, node: nil)
            draft?.category = .image
        }
    }

    /// Annotates the spacing between the selection and the measured view.
    func beginMeasureAnnotation(line: PageInspection.MeasureLine?) {
        beginReviewDraft { [self] in
            guard screenshot != nil, let a = selected, let b = measuredNode,
                  let ab = displayBounds(of: a), let bb = measureBounds(of: b) else { return }
            let lines = line.map { [$0] } ?? measureEdgeLines
            let measurements = lines.map {
                DesignReview.Measurement(label: Self.label(for: $0), px: $0.length, dp: dp($0.length),
                                         x1: $0.x1, y1: $0.y1, x2: $0.x2, y2: $0.y2)
            }
            let aKind = displayBoundsKind(for: a), bKind = measureBoundsKind(for: b)
            let kind = aKind == .visualEstimate ? aKind : (bKind == .layout ? aKind : bKind)
            let completeness = boundsCompleteness(for: a) == boundsCompleteness(for: b)
                ? boundsCompleteness(for: a) : .unknown
            let target = DesignReview.Target(kind: .measure, locator: locator(for: a),
                                             other: DesignReview.Locator(node: b, fragment: PageInspection.owningFragment(of: b, in: fragments)?.name),
                                             bounds: DesignReview.union(ab, bb), measurements: measurements,
                                             boundsKind: kind, boundsCompleteness: completeness,
                                             captureID: currentCaptureID, coordinateSpace: snapshot?.coordinateSpace)
            var actual = [DesignReview.Property(key: "boundsSource", label: L("Bounds Source"),
                                               value: "\(boundsLabel(for: kind)) · \(boundsCompletenessLabel(completeness))")]
            actual += measurements.enumerated().map { i, m in
                DesignReview.Property(key: "measure.\(i)", label: m.label, value: L("%@ dp (%@ px)", m.dp, m.px))
            }
            draft = newDraft(target: target, focus: measurements.count == 1 ? "measure.0" : nil, actual: actual, node: a)
            draft?.category = .layout
        }
    }

    func editAnnotation(_ id: String) {
        beginReviewDraft { [self] in
            guard let at = review.indexPath(of: id) else { return }
            let page = review.pages[at.page]
            let a = page.annotations[at.item]
            let onScreen = page.id == currentPageID && screenshot != nil
            draft = ReviewDraft(id: a.id, isNew: false, pageID: page.id, presentation: onScreen ? .popover : .sheet,
                                target: a.target, category: a.category, severity: a.severity, expected: a.expected,
                                comment: a.comment, focus: a.focus, actual: a.actual, status: a.status, agentNote: a.agentNote,
                                crop: a.crop, createdAt: a.createdAt, node: nil)
            focusedAnnotationID = id
            if onScreen { selectNode(for: a) }
        }
    }

    func cancelDraft() {
        guard !isReviewBusy else { return }
        draft = nil
        reviewSaveState = reviewTitle == review.title ? .saved : .pending
    }

    var draftHasContent: Bool {
        guard let draft else { return false }
        return !draft.comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !draft.expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Closing the editor by clicking elsewhere keeps what was typed; only an empty draft is dropped.
    func dismissDraft(restoringSheetOnFailure: Bool = true) {
        Task { @MainActor in
            if !(await finishReviewEditing()), draft != nil, restoringSheetOnFailure {
                // A transient popover may already have closed. Restore the retained input in a sheet.
                draft?.presentation = .sheet
            }
        }
    }

    @discardableResult
    func commitDraft() async -> Bool {
        while let pending = reviewOperation { if !(await pending.value) { return false } }
        guard var d = draft else { return true }
        guard reviewReady, draftHasContent else {
            reviewSaveState = .failed(L("An expected value or description is required"))
            return false
        }
        if d.isNew, d.target.kind != .region, let node = d.node, d.target.locator?.sources.isEmpty ?? false {
            d.target.locator?.sources = sourceHits(for: node)
        }
        if fragmentDetailsReady {
            if let owner = resolvedFragmentOwner(d.target.locator, bounds: d.target.kind == .node ? d.target.bounds : nil) {
                d.target.locator?.fragment = owner
            }
            if let owner = resolvedFragmentOwner(d.target.other, bounds: nil) { d.target.other?.fragment = owner }
        }
        let annotation = DesignReview.Annotation(id: d.id, category: d.category, severity: d.severity,
                                                 comment: d.comment.trimmingCharacters(in: .whitespacesAndNewlines),
                                                 expected: d.expected.trimmingCharacters(in: .whitespacesAndNewlines),
                                                 focus: d.focus, actual: d.actual, status: d.status, agentNote: d.agentNote,
                                                 target: d.target, crop: d.crop, createdAt: d.createdAt)
        let created = d.pageID == nil ? makeCurrentPage() : nil
        let page = created?.page
        guard let pageID = d.pageID ?? page?.id else { return false }
        guard await applyReviewChange(.annotation(annotation, pageID: pageID, newPage: page,
                                                 image: page == nil ? nil : screenshotData)) else { return false }
        if let created {
            currentPageID = created.page.id
            persistTree(created.tree, pageID: created.page.id)
        }
        if d.isNew, let node = d.node, d.target.kind != .region {
            pendingSourceAnnotation = (d.id, node)
            reviewSourcesDidUpdate()
        }
        if draft?.id == d.id { draft = nil }
        reviewSaveState = reviewTitle == review.title ? .saved : .pending
        focusedAnnotationID = d.id
        return true
    }

    func deleteAnnotation(_ id: String) {
        Task { @MainActor in
            guard await flushReviewTitle(), await applyReviewChange(.deleteAnnotation(id)) else { return }
            if focusedAnnotationID == id { focusedAnnotationID = nil }
            if draft?.id == id { draft = nil }
        }
    }

    func moveAnnotation(_ id: String, by offset: Int) {
        Task { @MainActor in
            guard await finishReviewEditing() else { return }
            _ = await applyReviewChange(.moveAnnotation(id, offset))
        }
    }

    func removePage(_ id: String) {
        Task { @MainActor in
            guard await finishReviewEditing(), await applyReviewChange(.removePage(id)) else { return }
            if currentPageID == id { currentPageID = nil }
        }
    }

    // MARK: Pages

    var currentPageAnnotations: [DesignReview.Annotation] {
        guard let currentPageID else { return [] }
        return review.pages.first { $0.id == currentPageID }?.annotations ?? []
    }

    /// Adds the current capture to the review as a new page and returns its id.
    @discardableResult
    func addCurrentPage() async -> String? {
        guard await finishReviewEditing() else { return nil }
        if let currentPageID { return currentPageID }
        guard let created = makeCurrentPage(), await applyReviewChange(.addPage(created.page, screenshotData)) else { return nil }
        currentPageID = created.page.id
        persistTree(created.tree, pageID: created.page.id)
        return created.page.id
    }

    private func makeCurrentPage() -> (page: DesignReview.Page, tree: Data?)? {
        guard !isCapturing, screenshot != nil, !screenshotData.isEmpty, let captureStartedAt, let liveCapture else { return nil }
        let id = UUID().uuidString
        let file = id + ".png"
        let tree = snapshot.flatMap { try? SnapshotOracle.encode($0) }
        let page = DesignReview.Page(id: id, activity: activity?.className, package: activity?.package,
                                     fragments: fragments.map(\.name), density: density,
                                     screenWidth: Int(pixelSize.width), screenHeight: Int(pixelSize.height),
                                     screenshot: file, layoutSource: backend, capturedAt: captureStartedAt, sources: pageSourceHits(),
                                     capture: liveCapture,
                                     fragmentDetails: fragmentDetailsReady ? fragments.map(DesignReview.Fragment.init) : nil,
                                     treeFile: tree == nil ? nil : SnapshotOracle.fileName(for: id))
        return (page, tree)
    }

    /// Best effort: the page is already saved, so a failed sidecar write must not
    /// fail the edit. The packager simply omits a tree that is not on disk.
    private func persistTree(_ data: Data?, pageID: String) {
        guard let data else { return }
        let name = review.pages.first { $0.id == pageID }?.treeFile ?? SnapshotOracle.fileName(for: pageID)
        do {
            try reviewRepository.writeSidecar(data, name: name, sessionID: review.id)
        } catch {
            DiagnosticLog.shared.warning("review", "Tree sidecar \(name) was not written: \(error.localizedDescription)")
        }
    }

    private func pageSourceHits() -> [DesignReview.SourceHit] {
        sources.filter { $0.term.kind == .activity || $0.term.kind == .fragment }.compactMap { group in
            group.matches.first.map {
                DesignReview.SourceHit(kind: group.term.kind.rawValue, path: relativePath($0.path), line: $0.line, preview: $0.preview)
            }
        }
    }

    private func resolvedFragmentOwner(_ locator: DesignReview.Locator?, bounds: PageInspection.Rect?) -> String? {
        guard let locator else { return nil }
        let matches = visibleNodes.filter { node in
            let candidate = DesignReview.Locator(node: node, fragment: nil)
            return candidate.className == locator.className && candidate.resourceID == locator.resourceID
                && candidate.text == locator.text && candidate.contentDescription == locator.contentDescription
                && candidate.ancestry == locator.ancestry && (bounds == nil || node.bounds == bounds)
        }
        guard matches.count == 1 else { return nil }
        return PageInspection.owningFragment(of: matches[0], in: fragments)?.name
    }

    /// Fragment evidence must not depend on ripgrep finding a source file.
    /// Export also crosses this seam to flush a completed read before rendering.
    @discardableResult
    func persistCurrentFragments() async -> Bool {
        while let pending = reviewOperation { _ = await pending.value }
        guard !isCapturing, fragmentDetailsReady, let captureID = liveCapture?.id else { return true }
        // The first page commit may have reached the projection before currentPageID is assigned.
        guard let page = review.pages.first(where: { $0.id == currentPageID })
            ?? review.pages.last(where: { $0.capture?.id == captureID }),
              page.capture?.id == captureID else { return true }
        let details = fragments.map(DesignReview.Fragment.init)
        var owners: [String: String] = [:], otherOwners: [String: String] = [:]
        for annotation in page.annotations {
            owners[annotation.id] = resolvedFragmentOwner(annotation.target.locator,
                bounds: annotation.target.kind == .node ? annotation.target.bounds : nil)
            otherOwners[annotation.id] = resolvedFragmentOwner(annotation.target.other, bounds: nil)
        }
        guard page.fragmentDetails != details || page.annotations.contains(where: { annotation in
            owners[annotation.id].map { $0 != annotation.target.locator?.fragment } == true
                || otherOwners[annotation.id].map { $0 != annotation.target.other?.fragment } == true
        }) else { return true }
        return await applyReviewChange(.fragments(pageID: page.id, details: details, owners: owners, otherOwners: otherOwners))
    }

    /// Fills in source hits that arrived after the annotation or page was saved.
    func reviewSourcesDidUpdate() {
        guard let pageID = currentPageID else { return }
        reviewSourceEpoch += 1
        let sourceEpoch = reviewSourceEpoch
        let sessionID = review.id, epoch = reviewContextEpoch
        let hits = pageSourceHits(), names = fragments.map(\.name)
        let pending = pendingSourceAnnotation
        let annotationHits = pending.flatMap { $0.node === selected ? sourceHits(for: $0.node) : nil } ?? []
        Task { @MainActor in
            while let operation = reviewOperation { _ = await operation.value }
            guard review.id == sessionID, reviewContextEpoch == epoch, reviewSourceEpoch == sourceEpoch,
                  review.pages.contains(where: { $0.id == pageID }) else { return }
            if await applyReviewChange(.sources(pageID: pageID, page: hits, fragments: names,
                                                annotationID: pending?.id, annotation: annotationHits)),
               pendingSourceAnnotation?.id == pending?.id, !annotationHits.isEmpty {
                pendingSourceAnnotation = nil
            }
        }
    }

    /// Selects the live view an annotation of the current page points at.
    func selectNode(for annotation: DesignReview.Annotation) {
        focusedAnnotationID = annotation.id
        guard annotation.target.kind != .region, let locator = annotation.target.locator else { return }
        let bounds = annotation.target.kind == .node ? annotation.target.bounds : nil
        if let node = DesignReview.bestMatch(for: locator, bounds: bounds, in: visibleNodes), node !== selected { selected = node }
    }

    // MARK: Images

    /// Thumbnail of an annotation's crop with its target outlined.
    func thumbnail(for annotation: DesignReview.Annotation, page: DesignReview.Page) -> NSImage? {
        let bounds = annotation.target.bounds
        let measures = annotation.target.measurements.map { "\($0.x1),\($0.y1),\($0.x2),\($0.y2),\($0.dp)" }.joined(separator: ":")
        let key = "thumb:\(page.id):\(annotation.id):\(annotation.number):\(annotation.severity.rawValue):\(annotation.target.kind.rawValue):"
            + "\(annotation.crop.x),\(annotation.crop.y),\(annotation.crop.width),\(annotation.crop.height):"
            + "\(bounds.x),\(bounds.y),\(bounds.width),\(bounds.height):\(measures)"
        if let cached = reviewImageCache[key] { return cached }
        guard let url = try? reviewRepository.imageURL(sessionID: review.id, file: page.screenshot),
              let image = autoreleasepool(invoking: { ReviewRenderer.thumbnail(annotation, url: url) }) else { return nil }
        reviewImageCache[key] = image
        return image
    }

    // MARK: Export

    /// Clipboard exports are separate from the editable repository, including review.json.
    func copyReviewMarkdown(to pasteboard: NSPasteboard = .general) async {
        guard !copyingReview else { return }
        copyingReview = true
        defer { copyingReview = false }
        guard await finishReviewEditing(), await persistCurrentFragments() else { return }
        let session = review
        let repository = reviewRepository
        let folder = repository.root.appendingPathComponent(".clipboard-exports")
            .appendingPathComponent(UUID().uuidString)
        let images = folder.appendingPathComponent("images")
        let json = folder.appendingPathComponent("review.json")
        do {
            let md = try await Task.detached(priority: .userInitiated) {
                try ReviewRenderer.writeImages(for: session, repository: repository, to: images)
                try DesignReview.exportJSON(session).write(to: json, options: .atomic)
                return DesignReview.markdown(session, options: .init(imageBase: images.path, dataPath: json.path))
            }.value
            pasteboard.clearContents()
            pasteboard.setString(md, forType: .string)
            if review.id == session.id {
                status = L("Copied Markdown for %@ annotations; images are in %@", session.annotationCount, images.path)
            }
            DiagnosticLog.shared.info("review", "Copied Markdown: \(session.pages.count) pages · \(session.annotationCount) annotations")
        } catch {
            let message = L("Copy failed: %@", error.localizedDescription)
            if review.id == session.id { status = message }
            DiagnosticLog.shared.error("review", message)
        }
    }

    /// Writes `review.md`, `review.json` and `images/` into a new folder under `parent`.
    @discardableResult
    func exportReview(to parent: URL) async -> URL? {
        guard await finishReviewEditing(), await persistCurrentFragments() else { return nil }
        let fm = FileManager.default
        let name = DesignReview.folderName(for: review, date: Date())
        var folder = parent.appendingPathComponent(name)
        var n = 2
        while fm.fileExists(atPath: folder.path) { folder = parent.appendingPathComponent("\(name)-\(n)"); n += 1 }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try ReviewRenderer.writeImages(for: review, repository: reviewRepository, to: folder.appendingPathComponent("images"))
            try Data(DesignReview.markdown(review).utf8).write(to: folder.appendingPathComponent("review.md"))
            try DesignReview.exportJSON(review).write(to: folder.appendingPathComponent("review.json"))
            status = L("Exported to %@", folder.path)
            DiagnosticLog.shared.info("review", "Exported design review: \(folder.path) · \(review.pages.count) pages · \(review.annotationCount) annotations")
            return folder
        } catch {
            status = L("Export failed: %@", error.localizedDescription)
            DiagnosticLog.shared.error("review", status)
            return nil
        }
    }
}

#endif
