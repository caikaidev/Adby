#if os(macOS)
import AppKit
import Foundation
import AdbyCore

/// State for inspect mode in the mirror column. Owns its own ADB calls so
/// Logcat, the mirror session and scripts are never touched.
@MainActor
final class PageInspectorModel: ObservableObject {
    typealias Node = PageInspection.Node

    struct SourceGroup: Identifiable {
        let term: PageInspection.SearchTerm
        var matches: [PageInspection.SourceMatch]
        var truncated = false
        var id: String { term.kind.rawValue + ":" + term.label }
    }

    struct DrawableUsage: Identifiable {
        let ref: PageInspection.DrawableRef
        let files: [PageInspection.DrawableFile]
        var id: String { "\(ref.path):\(ref.line):\(ref.attribute)=\(ref.value)" }
    }

    struct PickedColor: Equatable {
        let x: Int, y: Int
        let red: Int, green: Int, blue: Int, alpha: Int
        var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
        var nsColor: NSColor {
            NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255)
        }
    }

    @Published private(set) var screenshot: NSImage?
    @Published private(set) var pixelSize = CGSize.zero
    @Published private(set) var snapshot: PageInspection.Snapshot?
    /// Differences from the previous capture of the same page kind and backend.
    /// nil on the first capture, after a backend change and after a reset.
    @Published private(set) var snapshotDiff: SnapshotDiff.Result?
    @Published private(set) var density: Int?
    @Published private(set) var pageKind: PageInspection.PageKind = .unconfirmed
    @Published private(set) var boundsKind: PageInspection.BoundsKind = .unknown
    @Published private(set) var boundsCompleteness: PageInspection.BoundsCompleteness = .unknown
    @Published private(set) var captureStability: PageInspection.CaptureStability = .unknown
    @Published private(set) var activity: PageInspection.ActivityName?
    /// On-screen fragments, outermost first.
    @Published private(set) var fragments: [PageInspection.FragmentInfo] = []
    private(set) var fragmentDetailsReady = false
    @Published private(set) var fragmentStatus = ""
    @Published private(set) var isCapturing = false
    @Published var status = L("Click Capture Page to read the page currently shown on the device")
    @Published private(set) var backend = ""
    @Published private(set) var capturedSerial = ""
    @Published var selected: Node? { didSet { if oldValue !== selected { searchSources() } } }
    @Published var hovered: Node?
    @Published private(set) var pickCandidates: [Node] = []
    @Published private(set) var pickCandidateIndex = 0
    private var lastPickPoint: (x: Int, y: Int)?
    private var lastPickAt: Date?
    @Published private(set) var picked: PickedColor?
    @Published private(set) var sources: [SourceGroup] = []
    @Published private(set) var sourceCandidates = SourceCandidates.Result()
    @Published private(set) var sourceError = ""
    @Published private(set) var isSearching = false
    @Published private(set) var colorMatches: [PageInspection.ColorMatch] = []
    @Published private(set) var colorIndexSize = 0
    /// Image resources of the selected view; see `updateDrawables()`.
    @Published private(set) var drawables: [DrawableUsage] = []
    @Published private(set) var drawableNote: String?
    @Published var applicationOnly = true
    @Published var showAllBounds = false
    /// Overlapping rectangles default to their intersection; edge offsets are opt-in.
    @Published var showEdgeOffsets = false
    /// Accessibility boxes can include a 48 dp minimum touch target. When this is
    /// on, display and measurement use a screenshot-estimated content box instead.
    @Published var tightenAccessibilityToContent = true

    // Design review; logic in PageInspectorModel+Review.swift.
    let reviewRepository: ReviewRepository
    @Published var reviewSnapshot: ReviewWorkspaceSnapshot
    var review: DesignReview.Session { reviewSnapshot.session }
    @Published var reviewTitle = ""
    var reviewTitleEditRevision = 0
    @Published var reviewSaveState: ReviewSaveState = .loading
    @Published var reviewReady = false
    @Published var isReviewBusy = false
    @Published var recentReviews: [ReviewSummary] = []
    var reviewOperation: Task<Bool, Never>?
    var copyingReview = false
    var titleSaveTask: Task<Void, Never>?
    var reviewContextEpoch = 0
    var reviewSourceEpoch = 0
    var initialReviewProjectPath = ""
    private(set) var liveCapture: ReviewCapture?
    private(set) var captureStartedAt: Date?
    @Published var annotating = false
    @Published var draft: ReviewDraft?
    @Published var focusedAnnotationID: String?
    /// Page of the review that holds the current capture; nil until something is annotated on it.
    @Published var currentPageID: String?
    var pendingSourceAnnotation: (id: String, node: Node)?
    let reviewImageCache = ReviewImageCache()
    var keyMonitor: Any?
    /// Set while the main window's mirror column shows the inspector.
    var inspectModeActive = false
    var onExitInspectMode: (() -> Void)?

    private(set) var bitmap: NSBitmapImageRep?
    private(set) var screenshotData = Data()
    private var visualBoundsByNode: [Int: PageInspection.Rect] = [:]
    private var visualBoundsMisses: Set<Int> = []
    private var captureEpoch = 0
    private var searchEpoch = 0
    private let sourceSearch = LatestWorkQueue()
    private let resources = LatestWorkQueue()
    private let drawableWork = LatestWorkQueue()
    private var captureCancellation = CommandCancellation()
    private(set) var projectPath = ""
    private(set) var sourceRoots: [String] = []
    private(set) var colorIndex: [PageInspection.ColorResource] = []
    /// `drawable/ic_search` -> its files, best preview first.
    private(set) var drawableIndex: [String: [PageInspection.DrawableFile]] = [:]
    private var drawableEpoch = 0
    private var environment: [String: String] = [:]
    private var appPackage = ""

    init(repository: ReviewRepository = ReviewRepository()) {
        reviewRepository = repository
        reviewSnapshot = .init(session: DesignReview.Session(project: "", device: ""), generation: 0, canUndo: false)
    }

    /// Invalidates outstanding capture/source jobs before changing the owning workspace.
    func clearReviewCapture(project: String) {
        cancelInspectorWork()
        self.projectPath = project
        captureEpoch += 1
        searchEpoch += 1
        drawableEpoch += 1
        reviewContextEpoch += 1
        isCapturing = false
        isSearching = false
        screenshot = nil
        screenshotData = Data()
        bitmap = nil
        pixelSize = .zero
        snapshot = nil
        pageKind = .unconfirmed
        boundsKind = .unknown
        boundsCompleteness = .unknown
        captureStability = .unknown
        showEdgeOffsets = false
        visualBoundsByNode.removeAll()
        visualBoundsMisses.removeAll()
        sourceRoots = []
        activity = nil
        fragments = []
        fragmentDetailsReady = false
        fragmentStatus = ""
        annotating = false
        selected = nil
        pickCandidates = []
        pickCandidateIndex = 0
        lastPickPoint = nil
        lastPickAt = nil
        hovered = nil
        measureTarget = nil
        sources = []
        sourceCandidates = .init()
        sourceError = ""
        drawables = []
        fragments = []
        activity = nil
        density = nil
        capturedSerial = ""
        currentPageID = nil
        focusedAnnotationID = nil
        pendingSourceAnnotation = nil
        liveCapture = nil
        captureStartedAt = nil
        picked = nil
        colorMatches = []
        colorIndex = []
        colorIndexSize = 0
        drawableIndex = [:]
        drawableNote = nil
        backend = ""
        searchEpoch += 1
        drawableEpoch += 1
        reviewImageCache.removeAll()
        self.projectPath = project
        cancelSourceSearch()
    }

    var visibleNodes: [Node] { snapshot?.nodes(applicationOnly: applicationOnly).filter(\.isVisible) ?? [] }

    func dp(_ px: Int) -> String {
        guard let density else { return "?" }
        return PageInspection.formatPX(px, density: density)
    }

    func insetsText(_ i: PageInspection.Insets) -> String {
        if i.left == i.top && i.top == i.right && i.right == i.bottom { return L("All sides %@ dp", dp(i.left)) }
        return L("L %@ T %@ R %@ B %@ dp", dp(i.left), dp(i.top), dp(i.right), dp(i.bottom))
    }

    var currentCaptureID: String { snapshot?.captureID ?? "" }

    /// Diffs only comparable captures: a backend or page-kind switch means a
    /// different tree, so the previous one is not "the same page before".
    static func diff(from prior: PageInspection.Snapshot?, to captured: PageInspection.Snapshot) -> SnapshotDiff.Result? {
        guard let prior, prior.backend == captured.backend, prior.pageKind == captured.pageKind else { return nil }
        return SnapshotDiff.compare(prior, captured)
    }

    var pageKindLabel: String {
        switch pageKind {
        case .xml: return L("XML page")
        case .composeLayout: return L("Compose Inspector")
        case .composeSemantics: return L("Compose semantics")
        case .composeHostOnly: return L("Compose host only")
        case .mixed: return L("Mixed XML and Compose")
        case .unconfirmed: return L("Unconfirmed")
        }
    }

    var boundsKindLabel: String {
        switch boundsKind {
        case .layout: return L("Layout box")
        case .accessibility: return L("Accessibility box")
        case .visualEstimate: return L("Screenshot content box")
        case .manual: return L("Manual measurement")
        case .unknown: return L("Unknown bounds")
        }
    }

    func rawBoundsKind(for node: Node?) -> PageInspection.BoundsKind {
        node?.boundsKind ?? boundsKind
    }

    func boundsCompleteness(for node: Node?) -> PageInspection.BoundsCompleteness {
        node?.boundsKind == .accessibility ? .unknown : boundsCompleteness
    }

    var boundsCompletenessLabel: String { boundsCompletenessLabel(for: nil) }

    func boundsCompletenessLabel(for node: Node?) -> String {
        boundsCompletenessLabel(boundsCompleteness(for: node))
    }

    func boundsCompletenessLabel(_ completeness: PageInspection.BoundsCompleteness) -> String {
        switch completeness {
        case .full: return L("Full layout bounds")
        case .clipped: return L("Clipped bounds")
        case .unknown: return L("Clipping unknown")
        }
    }

    var captureStabilityLabel: String {
        switch captureStability {
        case .stable: return L("Stable")
        case .changed: return L("Page changed during capture")
        case .unknown: return L("Unknown")
        }
    }

    var relationLabel: String? {
        switch measureRelation {
        case .separate: return L("Separate")
        case .touching: return L("Edge contact")
        case .overlapping: return L("Bounds overlap")
        case .contains: return L("Contains")
        case .equal: return L("Same bounds")
        case nil: return nil
        }
    }

    /// The second view of a spacing measurement (⇧-click); the selection is the first.
    @Published var measureTarget: Node?
    /// Held ⌥ measures from the selection to the hovered view.
    @Published private(set) var optionDown = false
    private var flagsMonitor: Any?

    func startModifierMonitor() {
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.optionDown = event.modifierFlags.contains(.option)
            return event
        }
    }

    func stopModifierMonitor() {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        optionDown = false
    }

    /// The view measured against the selection: ⌥-hovered first, then the pinned target.
    var measuredNode: Node? {
        if optionDown, let hovered, hovered !== selected { return hovered }
        return measureTarget === selected ? nil : measureTarget
    }

    var measureRelation: PageInspection.RectRelation? {
        guard let a = displayBounds(of: selected), let b = measureBounds(of: measuredNode) else { return nil }
        return PageInspection.relation(from: a, to: b)
    }

    /// Positive-area intersection for overlapping rectangles.
    var measureOverlap: PageInspection.Rect? {
        guard let a = displayBounds(of: selected), let b = measureBounds(of: measuredNode) else { return nil }
        return PageInspection.intersection(a, b)
    }

    /// Enclosing box of the selection and target, used to keep labels off tiny views.
    var measureUnion: PageInspection.Rect? {
        guard let a = displayBounds(of: selected), let b = measureBounds(of: measuredNode) else { return nil }
        let x = min(a.x, b.x), y = min(a.y, b.y)
        return PageInspection.Rect(x: x, y: y, width: max(a.maxX, b.maxX) - x, height: max(a.maxY, b.maxY) - y)
    }

    /// Measuring against an ancestor uses its raw rectangle: tightening it to
    /// visible content would swallow the padding that separates the selection
    /// from the outer background and report almost no inset.
    func measureBounds(of node: Node?) -> PageInspection.Rect? {
        guard let node else { return nil }
        if let selected, selected.ancestry.contains(where: { $0 === node }) { return node.bounds }
        return displayBounds(of: node)
    }

    var coordinateTransform: PageInspection.CoordinateTransform { .init(snapshot?.coordinateSpace) }

    /// Bounds used for display and measurement, in logical display pixels.
    func displayBounds(of node: Node?) -> PageInspection.Rect? {
        guard let node, let original = node.bounds else { return nil }
        return enabledVisualBounds(of: node) ?? original
    }

    func displayBoundsKind(for node: Node?) -> PageInspection.BoundsKind {
        guard let node, enabledVisualBounds(of: node) != nil else { return rawBoundsKind(for: node) }
        return .visualEstimate
    }

    func measureBoundsKind(for node: Node) -> PageInspection.BoundsKind {
        if let selected, selected.ancestry.contains(where: { $0 === node }) { return rawBoundsKind(for: node) }
        return displayBoundsKind(for: node)
    }

    private func enabledVisualBounds(of node: Node) -> PageInspection.Rect? {
        guard tightenAccessibilityToContent, rawBoundsKind(for: node) == .accessibility,
              !node.hasViewProperties else { return nil }
        return visualBounds(of: node)
    }

    private func visualBounds(of node: Node) -> PageInspection.Rect? {
        if let cached = visualBoundsByNode[node.id] { return cached }
        if visualBoundsMisses.contains(node.id) { return nil }
        guard let bitmap, let bounds = node.bounds, let space = snapshot?.coordinateSpace, let density,
              ScreenshotContentBounds.isPossibleTouchTarget(node, density: density) else {
            visualBoundsMisses.insert(node.id)
            return nil
        }
        let displaySize = CGSize(width: space.width, height: space.height)
        let exclusions = ScreenshotContentBounds.exclusions(for: node, among: visibleNodes)
        guard let estimate = ScreenshotContentBounds.estimate(bounds: bounds, bitmap: bitmap,
                                                              screenshotSize: pixelSize,
                                                              displaySize: displaySize,
                                                              excluding: exclusions) else {
            visualBoundsMisses.insert(node.id)
            return nil
        }
        visualBoundsByNode[node.id] = estimate
        return estimate
    }

    /// A gap is spacing on its own; edge offsets only make sense when one rectangle
    /// contains the other (the inset to its parent), so overlap stays opt-in.
    var measureLines: [PageInspection.MeasureLine] {
        guard let relation = measureRelation else { return [] }
        if relation == .overlapping, !showEdgeOffsets { return [] }
        guard let a = displayBounds(of: selected), let b = measureBounds(of: measuredNode) else { return [] }
        return PageInspection.measure(from: a, to: b)
    }

    /// Every edge line, used when an annotation records the raw measurement.
    var measureEdgeLines: [PageInspection.MeasureLine] {
        guard let a = displayBounds(of: selected), let b = measureBounds(of: measuredNode) else { return [] }
        return PageInspection.measure(from: a, to: b)
    }

    /// A single label for tiny gaps; individual labels would overlap.
    var compactMeasureSummary: String? {
        guard !showEdgeOffsets, measureRelation == .separate || measureRelation == .touching,
              let density else { return nil }
        return PageInspection.compactMeasurementSummary(measureLines, density: density)
    }

    func boundsLabel(for kind: PageInspection.BoundsKind) -> String {
        switch kind {
        case .layout: return L("Layout box")
        case .accessibility: return L("Accessibility box")
        case .visualEstimate: return L("Screenshot content box")
        case .manual: return L("Manual measurement")
        case .unknown: return L("Unknown bounds")
        }
    }

    static func label(for line: PageInspection.MeasureLine) -> String {
        switch (line.axis, line.kind) {
        case (.horizontal, .gap): return L("Horizontal Gap")
        case (.vertical, .gap): return L("Vertical Gap")
        case (.horizontal, .leading): return L("Left Edge Offset")
        case (.horizontal, .trailing): return L("Right Edge Offset")
        case (.vertical, .leading): return L("Top Edge Offset")
        case (.vertical, .trailing): return L("Bottom Edge Offset")
        }
    }

    func colorMatches(for argb: UInt32) -> [PageInspection.ColorMatch] {
        PageInspection.matchExactColor(argb, in: colorIndex)
    }

    func capture(serial: String, projectPath: String, sourceRoots: [String], package: String, environment: [String: String]) async {
        let requestedEpoch = captureEpoch
        guard !isCapturing, await finishReviewEditing(),
              captureEpoch == requestedEpoch, !Task.isCancelled,
              ReviewProject.normalizedPath(projectPath) == review.project else { return }
        guard !serial.isEmpty else {
            status = L("Select an online device first")
            DiagnosticLog.shared.warning("inspector", "Capture rejected: no online device selected")
            return
        }
        DiagnosticLog.shared.info("inspector", "Starting capture of \(serial) · App \(package.isEmpty ? "none" : package) · app windows only \(applicationOnly)")
        let started = Date()
        fragmentDetailsReady = false
        captureStartedAt = started
        liveCapture = ReviewCapture(id: UUID().uuidString, deviceSerial: serial)
        reviewContextEpoch += 1
        captureEpoch += 1
        captureCancellation.cancel()
        captureCancellation = CommandCancellation()
        let cancellation = captureCancellation
        let epoch = captureEpoch
        self.projectPath = projectPath
        self.sourceRoots = sourceRoots
        self.environment = environment
        loadResourceIndex()
        isCapturing = true
        status = L("Capturing screenshot and layout from %@…", serial)
        fragmentStatus = ""
        let cli = Self.findExecutable("android", environment: environment)
        DispatchQueue.global(qos: .userInitiated).async {
            let group = DispatchGroup()
            // Each job writes its own field; group.wait() orders the writes before the reads.
            let r = CaptureResults()
            group.enter()
            DispatchQueue.global().async {
                r.shot = Self.run("adb", ["-s", serial, "exec-out", "screencap", "-p"], env: environment, timeout: 20, cancellation: cancellation).1
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                r.densityOut = String(decoding: Self.run("adb", ["-s", serial, "shell", "wm", "density"], env: environment, timeout: 10, cancellation: cancellation).1, as: UTF8.self)
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                r.displaySizeOut = String(decoding: Self.run("adb", ["-s", serial, "shell", "wm", "size"], env: environment, timeout: 10, cancellation: cancellation).1, as: UTF8.self)
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                r.displayInfoOut = String(decoding: Self.run("adb", ["-s", serial, "shell", "dumpsys", "display"], env: environment, timeout: 10, cancellation: cancellation).1, as: UTF8.self)
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                r.activityOut = String(decoding: Self.run("adb", ["-s", serial, "shell", "dumpsys", "activity", "activities"], env: environment, timeout: 15, cancellation: cancellation).1, as: UTF8.self)
                let target = PageInspection.parseResumedActivity(r.activityOut)?.package ?? package
                let dump = Self.dumpLayout(serial: serial, package: target, cli: cli, env: environment, cancellation: cancellation)
                r.layout = dump.result; r.backend = dump.backend; r.pageKind = dump.pageKind
                group.leave()
            }
            group.enter()
            DispatchQueue.global().async {
                r.fontScaleOut = String(decoding: Self.run("adb", ["-s", serial, "shell", "settings", "get", "system", "font_scale"], env: environment, timeout: 10, cancellation: cancellation).1, as: UTF8.self)
                group.leave()
            }
            group.wait()
            guard !cancellation.isCancelled else { return }
            let afterShot = Self.run("adb", ["-s", serial, "exec-out", "screencap", "-p"], env: environment, timeout: 20, cancellation: cancellation).1
            guard !cancellation.isCancelled else { return }
            let resumed = PageInspection.parseResumedActivity(r.activityOut)
            let parsedDensity = PageInspection.parseDensity(r.densityOut)
            let parsedFontScale = Double(r.fontScaleOut.trimmingCharacters(in: .whitespacesAndNewlines))
            let displaySize = PageInspection.parseDisplaySize(r.displaySizeOut)
            let displayInfo = PageInspection.parseDisplayInfo(r.displayInfoOut)
            let shot = r.shot, layout = r.layout, backend = r.backend, pageKind = r.pageKind
            Task { @MainActor in
                guard !cancellation.isCancelled, self.captureEpoch == epoch else {
                    DiagnosticLog.shared.debug("inspector", "Discarding stale capture result (\(serial))")
                    return
                }
                self.finishCapture(serial: serial, shot: shot, afterShot: afterShot, layout: layout, backend: backend,
                                   pageKind: pageKind, density: parsedDensity, fontScale: parsedFontScale,
                                   displaySize: displaySize, displayInfo: displayInfo, activity: resumed, package: package)
                DiagnosticLog.shared.info("inspector", "Capture finished · \(DiagnosticLog.duration(since: started)) · layout \(backend.isEmpty ? "failed" : backend) · density \(parsedDensity.map(String.init) ?? "unknown") · Activity \(resumed.map { "\($0.package)/\($0.simpleName)" } ?? "unidentified") · screenshot \(Int(self.pixelSize.width))×\(Int(self.pixelSize.height)) · visible views \(self.visibleNodes.count)")
                if let resumed { self.loadFragments(serial: serial, activity: resumed, epoch: epoch) }
            }
        }
    }

    private func finishCapture(serial: String, shot: Data, afterShot: Data,
                               layout: Result<PageInspection.Snapshot, Error>, backend: String,
                               pageKind: PageInspection.PageKind, density: Int?, fontScale: Double?,
                               displaySize: PageInspection.DisplaySize?, displayInfo: PageInspection.CoordinateSpace?,
                               activity: PageInspection.ActivityName?, package: String) {
        isCapturing = false
        capturedSerial = serial
        self.backend = backend
        self.density = density
        self.activity = activity
        appPackage = activity?.package ?? package
        fragments = []
        picked = nil
        colorMatches = []
        hovered = nil
        measureTarget = nil
        // The editor was flushed before capture and is disabled while capture runs.
        currentPageID = nil
        focusedAnnotationID = nil
        pendingSourceAnnotation = nil
        screenshotData = shot
        visualBoundsByNode.removeAll()
        visualBoundsMisses.removeAll()
        if let rep = NSBitmapImageRep(data: shot) {
            bitmap = rep
            pixelSize = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            let image = NSImage(size: pixelSize)
            image.addRepresentation(rep)
            screenshot = image
        } else {
            bitmap = nil
            screenshot = nil
            pixelSize = .zero
        }
        var problems: [String] = []
        if screenshot == nil { problems.append(L("Screenshot failed: %@", String(decoding: shot.prefix(160), as: UTF8.self))) }
        switch layout {
        case .success(let value):
            var captured = value
            captured.pageKind = pageKind
            captured.backend = backend
            captured.captureID = liveCapture?.id ?? ""
            captured.capturedAt = captureStartedAt
            let motion = ScreenshotMotionDetector.changed(from: shot, to: afterShot)
            let stability: PageInspection.CaptureStability = motion == true ? .changed : (motion == false ? .stable : .unknown)
            captured.captureStability = stability
            captureStability = stability
            if pixelSize.width > 0, pixelSize.height > 0 {
                let space = PageInspection.captureSpace(
                    screenshot: .init(width: Int(pixelSize.width), height: Int(pixelSize.height)),
                    naturalDisplay: displaySize, displayInfo: displayInfo,
                    hierarchyRotation: captured.coordinateSpace?.rotation, density: density, fontScale: fontScale)
                captured.coordinateSpace = space
                self.density = space.density
            }
            snapshotDiff = Self.diff(from: snapshot, to: captured)
            snapshot = captured
            self.pageKind = captured.pageKind
            boundsKind = captured.boundsKind
            boundsCompleteness = captured.boundsCompleteness
        case .failure(let error):
        snapshot = nil
        snapshotDiff = nil
            self.pageKind = .unconfirmed
            boundsKind = .unknown
            boundsCompleteness = .unknown
            captureStability = .unknown
            problems.append(L("Failed to read layout: %@", error.localizedDescription))
        }
        selected = nil
        pickCandidates = []
        pickCandidateIndex = 0
        lastPickPoint = nil
        lastPickAt = nil
        if problems.isEmpty, snapshot?.hasLocalTargets() == false {
            status = L("No smaller controls found. Use Annotate and drag to select a region.")
        } else if problems.isEmpty {
            let count = visibleNodes.count
            status = L("Captured at %@ · %@ visible views · click the screenshot to select a view and pick a color, right-click a view to annotate it",
                       Self.timeFormatter.string(from: Date()), count)
        } else {
            status = problems.joined(separator: L("; "))
            DiagnosticLog.shared.error("inspector", "Capture problems (\(serial)): " + status)
        }
        searchSources()
    }

    /// `dumpsys activity top` dumps every task, so one unresponsive app elsewhere
    /// can exhaust dumpsys's default 10 s budget before the target is printed;
    /// `-t 60` raises it. Fragments load after the screenshot is already usable.
    private func loadFragments(serial: String, activity: PageInspection.ActivityName, epoch: Int) {
        fragmentStatus = L("Reading Fragments…")
        let env = environment
        let cancellation = captureCancellation
        DispatchQueue.global(qos: .utility).async {
            let (code, data) = Self.run("adb", ["-s", serial, "shell", "dumpsys", "-t", "60", "activity", "top"], env: env, timeout: 70, cancellation: cancellation)
            guard !cancellation.isCancelled else { return }
            let output = String(decoding: data, as: UTF8.self)
            let visible = PageInspection.parseVisibleFragments(dumpsysTop: output, activity: activity,
                                                               isCancelled: { cancellation.isCancelled })
            let sectionFound = output.contains("ACTIVITY " + activity.package + "/")
            Task { @MainActor in
                guard !cancellation.isCancelled, self.captureEpoch == epoch else { return }
                self.fragments = visible
                self.fragmentDetailsReady = code == 0 && sectionFound
                DiagnosticLog.shared.info("inspector", "Fragments (\(activity.simpleName)): exit \(code) · Activity section found \(sectionFound) · " + (visible.isEmpty ? "none" : visible.map(\.name).joined(separator: ", ")))
                if code != 0 && visible.isEmpty { self.fragmentStatus = L("Read timed out or failed") }
                else if !sectionFound { self.fragmentStatus = L("Not found: dumpsys did not output this Activity; try capturing again later") }
                else { self.fragmentStatus = "" }
                _ = await self.persistCurrentFragments()
                guard !cancellation.isCancelled, self.captureEpoch == epoch else { return }
                self.searchSources()
            }
        }
    }

    // MARK: Interaction

    var selectedOwner: PageInspection.FragmentInfo? {
        selected.flatMap { PageInspection.owningFragment(of: $0, in: fragments) }
    }

    private func candidates(atPixelX x: Int, y: Int) -> [Node] {
        let p = coordinateTransform.displayPoint(x: x, y: y)
        return snapshot?.candidates(x: p.x, y: p.y, applicationOnly: applicationOnly,
                                    contentBounds: enabledVisualBounds(of:)) ?? []
    }

    func node(atPixelX x: Int, y: Int) -> Node? {
        candidates(atPixelX: x, y: y).first
    }

    func click(pixelX x: Int, y: Int) {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        if flags.contains(.shift), selected != nil {
            measureTarget = node(atPixelX: x, y: y)
            return
        }
        let point = (x: x, y: y)
        let repeated = lastPickPoint.map { $0 == point } == true
            && lastPickAt.map { Date().timeIntervalSince($0) < 0.8 } == true
        if repeated, canCycleCandidates {
            cycleCandidate(by: 1)
        } else {
            let candidates = candidates(atPixelX: x, y: y)
            pickCandidates = candidates
            pickCandidateIndex = 0
            lastPickPoint = point
            selected = candidates.first
        }
        lastPickAt = Date()
        picked = color(atX: x, y: y)
        updateColorMatches()
        if annotating, let selected { beginAnnotation(node: selected, focus: nil) }
    }

    var canCycleCandidates: Bool {
        guard pickCandidates.count > 1, let selected else { return false }
        return pickCandidates.contains { $0 === selected }
    }

    var currentPickCandidateIndex: Int? {
        guard let selected else { return nil }
        return pickCandidates.firstIndex { $0 === selected }
    }

    func cycleCandidate(by delta: Int) {
        guard canCycleCandidates, let selected,
              let current = pickCandidates.firstIndex(where: { $0 === selected }) else { return }
        let next = (current + delta + pickCandidates.count) % pickCandidates.count
        pickCandidateIndex = next
        self.selected = pickCandidates[next]
    }

    /// Selects the view at a screenshot pixel and opens the annotation editor on it.
    @discardableResult
    func annotate(atPixelX x: Int, y: Int) -> Bool {
        guard screenshot != nil, let node = node(atPixelX: x, y: y) else { return false }
        if draft != nil { dismissDraft() }
        selected = node
        picked = color(atX: x, y: y)
        updateColorMatches()
        beginAnnotation(node: node, focus: nil)
        return true
    }

    private var searchRoots: [String] { projectPath.isEmpty ? [] : [projectPath] + sourceRoots }

    func configureSources(project: String, extraRoots: [String]) {
        guard projectPath != project || sourceRoots != extraRoots else { return }
        cancelSourceSearch()
        resources.cancel()
        drawableWork.cancel()
        drawableEpoch += 1
        projectPath = project
        sourceRoots = extraRoots
        if screenshot != nil { loadResourceIndex(); searchSources() }
    }

    /// Refresh the same manifest used by source search and mapping.
    private func loadResourceIndex() {
        let roots = searchRoots
        guard !roots.isEmpty else { colorIndex = []; colorIndexSize = 0; return }
        let epoch = captureEpoch
        resources.submit { [weak self] cancellation in
            guard let files = try? SourceFileManifest.shared(roots: roots).files(cancellation: cancellation),
                  let matches = try? ProjectSources.matches(files: files, term: PageInspection.colorIndexTerm,
                                                            limit: 10_000, cancellation: cancellation) else { return }
            let index = PageInspection.parseColorResources(matches: matches.hits.map {
                .init(path: $0.path, line: $0.line, preview: $0.preview)
            }, isCancelled: { cancellation.isCancelled })
            let drawables = Dictionary(grouping: PageInspection.drawableFiles(paths: files)) { $0.type + "/" + $0.name }
                .mapValues(PageInspection.sortedDrawableFiles)
            Task { @MainActor in
                guard let self, !cancellation.isCancelled, self.captureEpoch == epoch else { return }
                self.colorIndex = index
                self.colorIndexSize = index.count
                self.drawableIndex = drawables
                self.updateColorMatches()
                self.updateDrawables()
            }
        }
    }

    private func updateColorMatches() {
        guard let picked else { colorMatches = []; return }
        colorMatches = PageInspection.matchColor(red: picked.red, green: picked.green, blue: picked.blue, in: colorIndex)
    }

    func color(atX x: Int, y: Int) -> PickedColor? {
        guard let bitmap, x >= 0, y >= 0, x < bitmap.pixelsWide, y < bitmap.pixelsHigh,
              let raw = bitmap.colorAt(x: x, y: y), let c = raw.usingColorSpace(.sRGB) else { return nil }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return PickedColor(x: x, y: y, red: byte(c.redComponent), green: byte(c.greenComponent),
                           blue: byte(c.blueComponent), alpha: byte(c.alphaComponent))
    }

    func summary(for node: Node) -> String {
        var lines: [String] = []
        lines.append(node.idName.isEmpty ? node.simpleClassName : "\(node.simpleClassName) #\(node.idName)")
        if let b = displayBounds(of: node) {
            let kind = displayBoundsKind(for: node)
            lines.append(L("Bounds: %@ · %@", boundsLabel(for: kind), boundsCompletenessLabel(for: node)))
            if kind == .visualEstimate {
                lines.append(L("Estimated from the screenshot; not a layout value. Automatic verification stays manual."))
            }
            lines.append(L("Size: %@ × %@ dp (%@ × %@ px)", dp(b.width), dp(b.height), b.width, b.height))
            lines.append(L("Position: x %@ dp, y %@ dp", dp(b.x), dp(b.y)))
            if let parent = node.parent?.bounds, node.hasViewProperties {
                lines.append(L("Inset in parent: L %@ · T %@ · R %@ · B %@ dp",
                               dp(b.x - parent.x), dp(b.y - parent.y), dp(parent.maxX - b.maxX), dp(parent.maxY - b.maxY)))
            }
        }
        if !node.text.isEmpty { lines.append(L("Text: %@", node.text)) }
        lines.append(L("Runtime View Properties"))
        lines.append(L("Margin: %@", node.margins.map(insetsText) ?? L("Unavailable")))
        lines.append(L("Padding: %@", node.padding.map(insetsText) ?? L("Unavailable")))
        if let parent = node.parent {
            let name = parent.idName.isEmpty ? parent.simpleClassName : "#" + parent.idName
            lines.append(L("Parent Padding") + " (\(name)): " + (parent.padding.map(insetsText) ?? L("Unavailable")))
        }
        lines.append(PageInspection.SpacingEvidence.explanation)
        if node.margins == nil && node.padding == nil {
            lines.append(PageInspection.SpacingEvidence.unavailableExplanation)
        }
        if let sp = node.textSizeSP { lines.append(L("Text size: %@ sp", PageInspection.formatDP(sp))) }
        if let c = node.textColor { lines.append(L("Text color: %@", PageInspection.hexARGB(c))) }
        if let c = node.backgroundColor, c != 0 { lines.append(L("Background: %@", PageInspection.hexARGB(c))) }
        if let other = measuredNode {
            let name = other.idName.isEmpty ? other.simpleClassName : "#" + other.idName
            if let relation = measureRelation {
                lines.append(L("Relation to %@: %@", name, relationLabel ?? relation.rawValue))
                if relation == .overlapping, let overlap = measureOverlap {
                    lines.append(L("Overlap: %@ × %@ dp", dp(overlap.width), dp(overlap.height)))
                }
            }
            for line in measureLines { lines.append(L("%@ to %@: %@ dp", Self.label(for: line), name, dp(line.length))) }
        }
        if let picked { lines.append(L("Picked color: %@ (at %@, %@)", picked.hex, picked.x, picked.y)) }
        if let activity {
            let owner = PageInspection.owningFragment(of: node, in: fragments)
            lines.append(L("Page: %@", activity.simpleName + (owner.map { " / " + $0.name } ?? "")))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Source search

    func searchSources() {
        sourceSearch.cancel()
        searchEpoch += 1
        let epoch = searchEpoch
        let roots = searchRoots
        drawableEpoch += 1
        drawables = []
        drawableNote = nil
        sourceCandidates = .init()
        sourceError = ""
        guard !roots.isEmpty else { sources = []; isSearching = false; updateDrawables(); return }
        let terms = PageInspection.searchTerms(activity: activity, fragments: fragments.map(\.name), node: selected,
                                               appPackage: appPackage.isEmpty ? nil : appPackage)
        sources = []
        sourceCandidates = .init()
        sourceError = ""
        isSearching = true
        let clues = SourceCandidates.Clues(id: selected?.idName ?? "", text: selected?.text ?? "",
            tag: selected?.sourceTag ?? "",
            layout: selected?.sourceLayout ?? "", owners: (activity.map { [$0.className] } ?? []) + fragments.map(\.name))
        sourceSearch.submit { [weak self] cancellation in
            do {
                let files = try SourceFileManifest.shared(roots: roots).files(cancellation: cancellation)
                var groups: [SourceGroup] = []
                for term in terms {
                    let result = try ProjectSources.matches(files: files, term: term, limit: 30, cancellation: cancellation)
                    groups.append(SourceGroup(term: term, matches: result.hits.map {
                        .init(path: $0.path, line: $0.line, preview: $0.preview)
                    }, truncated: result.truncated || result.skipped > 0))
                }
                let index = try SourceCandidateIndex.shared.snapshot(files: files, cancellation: cancellation)
                let candidates = try SourceCandidates.locate(clues, index: index, cancellation: cancellation)
                Task { @MainActor in
                    guard let self, !cancellation.isCancelled, self.searchEpoch == epoch else { return }
                    self.sources = groups
                    self.sourceCandidates = candidates
                    self.isSearching = false
                    self.reviewSourcesDidUpdate()
                    self.updateDrawables()
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    guard let self, !cancellation.isCancelled, self.searchEpoch == epoch else { return }
                    self.sourceError = message
                    self.isSearching = false
                }
            }
        }
    }

    func cancelSourceSearch() {
        sourceSearch.cancel()
        searchEpoch += 1
        isSearching = false
    }

    /// Window close, quit or project switch only. Annotation persistence is independent.
    func cancelInspectorWork() {
        captureCancellation.cancel()
        captureEpoch += 1
        drawableEpoch += 1
        resources.cancel()
        drawableWork.cancel()
        cancelSourceSearch()
        isCapturing = false
    }

    // MARK: Image resources

    /// Image resources of the selected view, from the layout element declaring its id
    /// and `R.drawable.x` on code lines that mention it. Runs after the source search.
    func updateDrawables() {
        drawableWork.cancel()
        drawableEpoch += 1
        let epoch = drawableEpoch
        guard let node = selected, !node.idName.isEmpty,
              let group = sources.first(where: { $0.term.kind == .viewID && $0.term.label == node.idName }) else {
            drawables = []
            drawableNote = nil
            return
        }
        let id = node.idName
        let layouts = PageInspection.layoutDeclarations(of: id, in: group.matches, sourceLayout: node.sourceLayout)
        let code = group.matches.filter { !$0.path.hasSuffix(".xml") }
        let index = drawableIndex
        let sourceLayout = node.sourceLayout
        let nodeKey = ObjectIdentifier(node)
        drawableWork.submit { cancellation in
            let files = Array(Set(layouts.matches.map(\.path))).sorted()
            var refs: [PageInspection.DrawableRef] = []
            for path in files {
                guard !cancellation.isCancelled else { return }
                guard let xml = try? ProjectSources.load(path, cancellation: cancellation) else { continue }
                refs += PageInspection.layoutDrawableRefs(xml: xml, path: path, viewID: id)
            }
            refs += code.flatMap(PageInspection.codeDrawableRefs)
            var seen = Set<PageInspection.DrawableRef>()
            let usages = refs.filter { seen.insert($0).inserted }.map { ref in
                DrawableUsage(ref: ref, files: ref.resourceType.flatMap { type in ref.resourceName.flatMap { index[type + "/" + $0] } } ?? [])
            }
            let note: String?
            if layouts.confirmed, let layout = sourceLayout {
                note = L("Layout reported by the device: %@", URL(fileURLWithPath: layout).lastPathComponent)
            } else if files.count > 1 {
                note = L("This id is declared in %@ layouts and the device did not report which one, so all are listed below", files.count)
            } else {
                note = nil
            }
            Task { @MainActor in
                guard !cancellation.isCancelled, self.drawableEpoch == epoch, let node = self.selected, ObjectIdentifier(node) == nodeKey else { return }
                self.drawables = usages
                self.drawableNote = note
                self.backfillDraftDrawables(for: node)
            }
        }
    }

    /// `src @drawable/ic_search（app/src/main/res/layout/home_top_bar.xml:35）`, for annotations.
    func drawableProperty(for node: Node) -> DesignReview.Property? {
        guard node === selected, !drawables.isEmpty else { return nil }
        let value = drawables.prefix(6).map { d in
            let raw = d.ref.attribute.split(separator: ":").last.map(String.init) ?? d.ref.attribute
            let attribute = raw == "code" ? L("Code") : raw
            return L("%@ %@ (%@:%@)", attribute, d.ref.value, relativePath(d.ref.path), d.ref.line)
        }.joined(separator: L("; "))
        return DesignReview.Property(key: "drawable", label: L("Image Resources"), value: value)
    }

    func moduleName(_ path: String) -> String {
        PageInspection.moduleName(path: path, roots: [projectPath] + sourceRoots)
    }

    /// Project files relative to the project; files under an extra root prefixed with that root's folder name.
    func relativePath(_ path: String) -> String {
        if path.hasPrefix(projectPath + "/") { return String(path.dropFirst(projectPath.count + 1)) }
        for root in sourceRoots where path.hasPrefix(root + "/") {
            return URL(fileURLWithPath: root).lastPathComponent + "/" + path.dropFirst(root.count + 1)
        }
        return path
    }

    // MARK: Process helpers

    /// The app's own View tree over JDWP when it is debuggable (exact margins, padding,
    /// text size and color); otherwise the accessibility tree.
    nonisolated private static func dumpLayout(serial: String, package: String, cli: String?, env: [String: String], cancellation: CommandCancellation)
        -> (result: Result<PageInspection.Snapshot, Error>, backend: String, pageKind: PageInspection.PageKind) {
        guard !cancellation.isCancelled else { return (.failure(CancellationError()), "", .unconfirmed) }
        var jdwpError = ""
        if !package.isEmpty {
            switch dumpViewTree(serial: serial, package: package, env: env, cancellation: cancellation) {
            case .success(let snapshot):
                if snapshot.hasVisibleComposeHost, !cancellation.isCancelled {
                    let (result, backend) = dumpAccessibilityLayout(serial: serial, cli: cli, env: env, cancellation: cancellation)
                    let accessibility = try? result.get()
                    let kind = PageInspection.Snapshot.classifyPage(native: snapshot, accessibility: accessibility, package: package)
                    if kind == .mixed, let accessibility {
                        let merged = snapshot.mergingComposeSemantics(accessibility, package: package)
                        return (.success(merged), "JDWP + " + backend, kind)
                    }
                    if let accessibility, snapshot.prefersComposeAccessibility(accessibility, package: package) {
                        DiagnosticLog.shared.info("inspector", "Compose host detected; using finer accessibility targets from \(backend) · page kind \(kind.rawValue)")
                        return (.success(accessibility), L("%@ (Compose semantics)", backend), kind)
                    }
                    DiagnosticLog.shared.info("inspector", "No finer Compose accessibility targets; keeping the JDWP View tree · page kind \(kind.rawValue)")
                    return (.success(snapshot), L("JDWP View tree"), kind)
                }
                // A custom host may expose virtual controls only through accessibility.
                if !snapshot.hasLocalTargets(), !cancellation.isCancelled {
                    let (result, backend) = dumpAccessibilityLayout(serial: serial, cli: cli, env: env, cancellation: cancellation)
                    if case .success(let accessibility) = result, accessibility.hasLocalTargets(package: package) {
                        DiagnosticLog.shared.info("inspector", "View tree has no local targets; using finer controls from \(backend)")
                        return (.success(accessibility), L("%@ (no View properties)", backend), .unconfirmed)
                    }
                }
                return (.success(snapshot), L("JDWP View tree"), .xml)
            case .failure(let error):
                jdwpError = error.localizedDescription
                DiagnosticLog.shared.info("inspector", "JDWP View tree unavailable, falling back to accessibility layout: \(jdwpError)")
            }
        }
        guard !cancellation.isCancelled else { return (.failure(CancellationError()), "", .unconfirmed) }
        let (result, backend) = dumpAccessibilityLayout(serial: serial, cli: cli, env: env, cancellation: cancellation)
        return (result, jdwpError.isEmpty || backend.isEmpty ? backend : L("%@ (no View properties)", backend), .unconfirmed)
    }

    nonisolated private static func dumpViewTree(serial: String, package: String, env: [String: String], cancellation: CommandCancellation) -> Result<PageInspection.Snapshot, Error> {
        let started = Date()
        let pidOut = String(decoding: run("adb", ["-s", serial, "shell", "pidof", package], env: env, timeout: 10, cancellation: cancellation).1, as: UTF8.self)
        guard let pid = pidOut.split(whereSeparator: \.isWhitespace).first.flatMap({ Int($0) }) else {
            return .failure(PageInspection.ParseErrorBox(L("%@ is not running", package)))
        }
        guard !cancellation.isCancelled else { return .failure(CancellationError()) }
        // Allocation must finish before cancellation: otherwise adb can create a
        // forward without returning its port, making precise cleanup impossible.
        let (code, out) = run("adb", ["-s", serial, "forward", "tcp:0", "jdwp:\(pid)"], env: env, timeout: 3)
        guard code == 0, let port = UInt16(String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .failure(PageInspection.ParseErrorBox(L("adb forward jdwp failed: %@", String(decoding: out.prefix(160), as: UTF8.self))))
        }
        defer { _ = run("adb", ["-s", serial, "forward", "--remove", "tcp:\(port)"], env: env, timeout: 10) }
        do {
            try ProjectSources.check(cancellation)
            let dumps = try JDWPViewDump.dump(port: port, timeout: 15, isCancelled: { cancellation.isCancelled })
            let snapshot = try PageInspection.parseViewDumps(dumps, package: package, isCancelled: { cancellation.isCancelled })
            let bytes = dumps.reduce(0) { $0 + $1.data.count }
            DiagnosticLog.shared.info("inspector", "JDWP View tree (pid \(pid)): \(snapshot.windows.count) windows · \(snapshot.nodes(applicationOnly: false).count) Views · \(bytes) B · \(DiagnosticLog.duration(since: started))")
            return .success(snapshot)
        } catch {
            return .failure(error)
        }
    }

    nonisolated private static func dumpAccessibilityLayout(serial: String, cli: String?, env: [String: String], cancellation: CommandCancellation) -> (Result<PageInspection.Snapshot, Error>, String) {
        var cliError = ""
        if let cli {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("adby-layout-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let (code, out) = run(cli, ["layout", "--device=\(serial)", "--full", "-o", file.path], env: env, timeout: 40, cancellation: cancellation)
            if code == 0, let data = try? Data(contentsOf: file) {
                do { return (.success(try PageInspection.parseAndroidCLILayout(data, isCancelled: { cancellation.isCancelled })), "android layout") }
                catch { cliError = error.localizedDescription }
            } else {
                cliError = String(decoding: out.suffix(200), as: UTF8.self)
            }
        }
        // Not combined with the CLI path on success: its instrumentation server
        // owns UiAutomation, and uiautomator dump is killed while it runs.
        guard !cancellation.isCancelled else { return (.failure(CancellationError()), "") }
        let (_, out) = run("adb", ["-s", serial, "exec-out", "uiautomator", "dump", "/dev/tty"], env: env, timeout: 30, cancellation: cancellation)
        let text = String(decoding: out, as: UTF8.self)
        do {
            let backend = cli == nil ? "uiautomator" : L("uiautomator (android layout failed)")
            return (.success(try PageInspection.parseUIAutomatorDump(text, isCancelled: { cancellation.isCancelled })), backend)
        } catch {
            let message = cliError.isEmpty ? error.localizedDescription : L("android layout: %@; uiautomator: %@", cliError, error.localizedDescription)
            return (.failure(PageInspection.ParseErrorBox(message)), "")
        }
    }

    nonisolated static func findExecutable(_ name: String, environment: [String: String]) -> String? {
        let dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return dirs.lazy.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// PATH for GUI launches, where the shell profile never runs: common tool
    /// directories plus the Android SDK platform-tools locations (ANDROID_HOME,
    /// ANDROID_SDK_ROOT, and the Android Studio default), then the inherited PATH.
    nonisolated static func augmentedPATH(environment: [String: String]) -> String {
        var entries = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let home = environment["HOME"] ?? NSHomeDirectory()
        var sdkRoots = [home + "/Library/Android/sdk"]
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let root = environment[key], !root.isEmpty { sdkRoots.append(root) }
        }
        entries.append(contentsOf: sdkRoots.map { $0 + "/platform-tools" })
        return entries.joined(separator: ":") + ":" + (environment["PATH"] ?? "")
    }

    /// Runs a command to completion; kills it after `timeout` seconds. Returns stdout+stderr bytes.
    nonisolated static func run(_ command: String, _ arguments: [String], env: [String: String], timeout: TimeInterval,
                                cancellation: CommandCancellation? = nil) -> (Int32, Data) {
        let start = Date()
        let result = CommandRunner.run(command, arguments, environment: env, timeout: timeout, cancellation: cancellation)
        let summary = "$ \(DiagnosticLog.commandLine(command, arguments)) → exit \(result.0) · \(DiagnosticLog.duration(since: start)) · \(result.1.count) B"
        let timedOut = result.0 == CommandRunner.timedOut
        // grep/rg exit 1 just means "no match".
        let noMatch = result.0 == 1 && (command.hasSuffix("/rg") || command == "grep")
        if (result.0 != 0 && !noMatch) || timedOut {
            let output = String(decoding: result.1.prefix(4_096), as: UTF8.self)
            DiagnosticLog.shared.warning("inspector", summary + (timedOut ? " (killed after \(Int(timeout))s timeout)" : "") + "\n" + DiagnosticLog.excerpt(output, limit: 400))
        } else {
            DiagnosticLog.shared.debug("inspector", summary)
        }
        return result
    }


    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

private final class CaptureResults: @unchecked Sendable {
    var shot = Data()
    var densityOut = ""
    var displaySizeOut = ""
    var displayInfoOut = ""
    var fontScaleOut = ""
    var activityOut = ""
    var layout: Result<PageInspection.Snapshot, Error> = .failure(PageInspection.ParseErrorBox(L("Not run")))
    var backend = ""
    var pageKind: PageInspection.PageKind = .unconfirmed
}

extension PageInspection {
    struct ParseErrorBox: Error, LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
#endif
