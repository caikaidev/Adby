import Foundation

/// Visual design review: annotations on captured pages, saved with enough
/// context (locator, measured values, screenshot crop) for an agent to find the
/// code, fix it and re-check it. Pure data and formatting; images are drawn by the app.
public enum DesignReview {
    public static let schema = "android-design-review/1"

    public enum Category: String, Codable, CaseIterable, Sendable {
        case layout, typography, color, copy, image, interaction, other
        public var label: String {
            switch self {
            case .layout: return L("Layout & Spacing")
            case .typography: return L("Typography")
            case .color: return L("Color")
            case .copy: return L("Copy")
            case .image: return L("Icons & Images")
            case .interaction: return L("Interaction")
            case .other: return L("Other")
            }
        }
        public var shortLabel: String {
            switch self {
            case .layout: return L("Spacing")
            case .typography: return L("Text Size")
            default: return label
            }
        }
    }

    public enum Severity: String, Codable, CaseIterable, Sendable {
        case blocker, major, minor
        public var label: String {
            switch self {
            case .blocker: return L("Blocker")
            case .major: return L("Major")
            case .minor: return L("Minor")
            }
        }
    }

    public enum Status: String, Codable, CaseIterable, Sendable {
        case pending, fixed, verified, wontfix
        public var label: String {
            switch self {
            case .pending: return L("Pending")
            case .fixed: return L("Fixed (Needs Verification)")
            case .verified: return L("Verified")
            case .wontfix: return L("Won't Fix")
            }
        }
        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Status(rawValue: raw) ?? .pending
        }
    }

    /// A source line found for the page or the view, path relative to the workspace.
    public struct SourceHit: Codable, Equatable, Sendable {
        public var kind: String
        public var path: String
        public var line: Int
        public var preview: String
        public init(kind: String, path: String, line: Int, preview: String) {
            self.kind = kind; self.path = path; self.line = line; self.preview = preview
        }
    }

    /// Clues that find the same view again in source code or in a later capture.
    /// `viewHash` changes on every run, so it is deliberately not stored.
    public struct Locator: Codable, Equatable, Sendable {
        public var resourceID: String
        public var idName: String
        public var className: String
        public var text: String
        public var contentDescription: String
        /// Root first, e.g. `FrameLayout`, `LinearLayout#top_bar`, `TextView#tv_title`.
        public var ancestry: [String]
        public var fragment: String?
        public var sources: [SourceHit]

        public init(resourceID: String = "", idName: String = "", className: String = "", text: String = "",
                    contentDescription: String = "", ancestry: [String] = [], fragment: String? = nil,
                    sources: [SourceHit] = []) {
            self.resourceID = resourceID; self.idName = idName; self.className = className; self.text = text
            self.contentDescription = contentDescription; self.ancestry = ancestry; self.fragment = fragment
            self.sources = sources
        }

        public init(node: PageInspection.Node, fragment: String?, sources: [SourceHit] = []) {
            self.init(resourceID: node.resourceID, idName: node.idName, className: node.className,
                      text: node.text, contentDescription: node.contentDescription,
                      ancestry: node.ancestry.map(DesignReview.pathComponent), fragment: fragment, sources: sources)
        }

        public var simpleClassName: String { className.split(separator: ".").last.map(String.init) ?? className }
        /// `TextView#tv_title`, `TextView "Settings"`.
        public var displayName: String {
            if !idName.isEmpty { return simpleClassName + "#" + idName }
            let label = !text.isEmpty ? text : contentDescription
            if !label.isEmpty { return L("%@ \"%@\"", simpleClassName, DesignReview.clip(label, 16)) }
            return simpleClassName.isEmpty ? L("Region") : simpleClassName
        }
    }

    static func pathComponent(_ node: PageInspection.Node) -> String {
        node.idName.isEmpty ? node.simpleClassName : node.simpleClassName + "#" + node.idName
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count <= limit ? flat : String(flat.prefix(limit)) + "…"
    }

    /// One automatically measured value. `key` names the property for acceptance
    /// criteria and for "annotate this row" entries.
    public struct Property: Codable, Equatable, Sendable {
        public var key: String
        public var label: String
        public var value: String
        public init(key: String, label: String, value: String) { self.key = key; self.label = label; self.value = value }
    }

    /// A pinned distance between the target and another view, in screen px.
    public struct Measurement: Codable, Equatable, Sendable {
        public var label: String
        public var px: Int
        public var dp: String
        public var x1: Int, y1: Int, x2: Int, y2: Int
        public init(label: String, px: Int, dp: String, x1: Int, y1: Int, x2: Int, y2: Int) {
            self.label = label; self.px = px; self.dp = dp; self.x1 = x1; self.y1 = y1; self.x2 = x2; self.y2 = y2
        }
    }

    public struct Target: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case node, region, measure }
        public var kind: Kind
        /// The view itself; for a region, the smallest view containing it.
        public var locator: Locator?
        /// The second view of a spacing measurement.
        public var other: Locator?
        /// The view's bounds, the drawn region, or the union of both measured views.
        public var bounds: PageInspection.Rect
        /// Texts of views inside a region, a hint for Compose and custom-drawn content.
        public var regionTexts: [String]
        public var measurements: [Measurement]
        /// Provenance of `bounds`; nil in legacy annotations.
        public var boundsKind: PageInspection.BoundsKind?
        public var boundsCompleteness: PageInspection.BoundsCompleteness?
        /// Capture the annotation was made on, so a re-check can reject another page.
        public var captureID: String?

        /// Space of node and measure geometry on the original capture.
        /// Legacy and manually drawn targets use screenshot coordinates for rendering.
        public var coordinateSpace: PageInspection.CoordinateSpace?

        public var screenshotBounds: PageInspection.Rect {
            PageInspection.CoordinateTransform(coordinateSpace).screenshotRect(bounds)
        }

        public init(kind: Kind, locator: Locator?, other: Locator? = nil, bounds: PageInspection.Rect,
                    regionTexts: [String] = [], measurements: [Measurement] = [],
                    boundsKind: PageInspection.BoundsKind? = nil,
                    boundsCompleteness: PageInspection.BoundsCompleteness? = nil,
                    captureID: String? = nil, coordinateSpace: PageInspection.CoordinateSpace? = nil) {
            self.kind = kind; self.locator = locator; self.other = other; self.bounds = bounds
            self.regionTexts = regionTexts; self.measurements = measurements
            self.boundsKind = boundsKind; self.boundsCompleteness = boundsCompleteness; self.captureID = captureID
            self.coordinateSpace = coordinateSpace
        }

        public var displayName: String {
            switch kind {
            case .node: return locator?.displayName ?? L("View")
            case .region:
                return L("Region %@×%@ px", bounds.width, bounds.height) + (locator.map { " · " + L("in %@", $0.displayName) } ?? "")
            case .measure: return L("Spacing %@ ↔ %@", locator?.displayName ?? "?", other?.displayName ?? "?")
            }
        }
    }

    public struct Annotation: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        /// Session-wide, 1-based, in page then list order; see `Session.renumber()`.
        public var number: Int
        public var category: Category
        public var severity: Severity
        public var comment: String
        public var expected: String
        /// `Property.key` the annotation was raised from, if any.
        public var focus: String?
        public var actual: [Property]
        public var status: Status
        public var agentNote: String
        public var target: Target
        /// Screenshot region for the annotation's image, in px.
        public var crop: PageInspection.Rect
        public var createdAt: Date

        public init(id: String = UUID().uuidString, number: Int = 0, category: Category, severity: Severity,
                    comment: String, expected: String = "", focus: String? = nil, actual: [Property] = [],
                    status: Status = .pending, agentNote: String = "", target: Target,
                    crop: PageInspection.Rect, createdAt: Date = Date()) {
            self.id = id; self.number = number; self.category = category; self.severity = severity
            self.comment = comment; self.expected = expected; self.focus = focus; self.actual = actual
            self.status = status; self.agentNote = agentNote; self.target = target; self.crop = crop
            self.createdAt = createdAt
        }

        public var focusProperty: Property? { focus.flatMap { key in actual.first { $0.key == key } } }

        /// `#3 [Major][Text Size] TextView#tv_title`.
        public var title: String { "#\(number) [\(severity.label)][\(category.shortLabel)] \(target.displayName)" }

        /// What a re-check must confirm, derived from the expected value.
        public var acceptance: String {
            let expected = self.expected.trimmingCharacters(in: .whitespacesAndNewlines)
            if let focus = focusProperty {
                return expected.isEmpty ? L("%@ is no longer %@, and the issue in the description is resolved", focus.label, focus.value)
                    : "\(focus.label) = \(expected)"
            }
            if !expected.isEmpty { return L("Matches expected: %@", expected) }
            return L("The issue in the description no longer appears in a new screenshot")
        }
    }

    /// Persistent Fragment evidence, without process-local view hashes.
    public struct Fragment: Codable, Equatable, Sendable {
        public let name: String
        public let tag: String
        public let depth: Int
        public let viewClass: String
        public let viewIDName: String
        public let viewWidth: Int
        public let viewHeight: Int

        public init(_ fragment: PageInspection.FragmentInfo) {
            name = fragment.name; tag = fragment.tag; depth = fragment.depth
            viewClass = fragment.viewClass; viewIDName = fragment.viewIDName
            viewWidth = fragment.viewWidth; viewHeight = fragment.viewHeight
        }
    }

    public struct Page: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var activity: String?
        public var package: String?
        public var fragments: [String]
        /// nil for legacy, incomplete or failed reads; [] for a completed read with no visible fragments.
        public var fragmentDetails: [Fragment]?
        public var density: Int?
        public var screenWidth: Int
        public var screenHeight: Int
        /// File name inside the session folder.
        public var screenshot: String
        public var layoutSource: String
        public var capturedAt: Date
        /// nil in legacy files: capturedAt alone is not a reliable capture interval.
        public var capture: ReviewCapture?
        /// Activity and Fragment class definitions.
        public var sources: [SourceHit]
        public var annotations: [Annotation]
        /// Sidecar tree oracle next to the screenshot (`SnapshotOracle`); nil for
        /// legacy pages and when the capture had no tree.
        public var treeFile: String?

        public init(id: String = UUID().uuidString, activity: String?, package: String?, fragments: [String],
                    density: Int?, screenWidth: Int, screenHeight: Int, screenshot: String, layoutSource: String = "",
                    capturedAt: Date = Date(), sources: [SourceHit] = [], annotations: [Annotation] = [],
                    capture: ReviewCapture? = nil, fragmentDetails: [Fragment]? = nil, treeFile: String? = nil) {
            self.id = id; self.activity = activity; self.package = package; self.fragments = fragments
            self.density = density; self.screenWidth = screenWidth; self.screenHeight = screenHeight
            self.screenshot = screenshot; self.layoutSource = layoutSource; self.capturedAt = capturedAt
            self.sources = sources; self.annotations = annotations
            self.capture = capture
            self.fragmentDetails = fragmentDetails
            self.treeFile = treeFile
        }

        public var activitySimpleName: String? { activity.map { $0.split(separator: ".").last.map(String.init) ?? $0 } }
        public var title: String {
            ([activitySimpleName ?? L("Unrecognized Page")] + fragments.map { $0.split(separator: ".").last.map(String.init) ?? $0 })
                .joined(separator: " / ")
        }
    }

    public struct Session: Codable, Equatable, Identifiable, Sendable {
        public var schema: String
        public var id: String
        public var title: String
        public var project: String
        public var projectID: String?
        /// Checkout the review was last sent to fix in, so follow-up sends
        /// default to the same worktree. Nil while the review has only been
        /// sent to the primary project.
        public var fixCheckoutPath: String?
        public var device: String
        public var createdAt: Date
        public var updatedAt: Date
        public var pages: [Page]

        public init(id: String = UUID().uuidString, title: String = "", project: String, device: String,
                    createdAt: Date = Date(), pages: [Page] = [], projectID: String? = nil,
                    fixCheckoutPath: String? = nil) {
            self.schema = DesignReview.schema; self.id = id; self.title = title; self.project = project
            self.device = device; self.createdAt = createdAt; self.updatedAt = createdAt; self.pages = pages
            self.projectID = projectID
            self.fixCheckoutPath = fixCheckoutPath
        }

        public var annotationCount: Int { pages.reduce(0) { $0 + $1.annotations.count } }
        public var displayTitle: String {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            return pages.first?.activitySimpleName.map { L("%@ Design Review", $0) } ?? L("Untitled Design Review")
        }

        public mutating func renumber() {
            var n = 0
            for p in pages.indices {
                for a in pages[p].annotations.indices { n += 1; pages[p].annotations[a].number = n }
            }
        }

        public func indexPath(of annotationID: String) -> (page: Int, item: Int)? {
            for (p, page) in pages.enumerated() {
                if let i = page.annotations.firstIndex(where: { $0.id == annotationID }) { return (p, i) }
            }
            return nil
        }

        public func annotation(_ id: String) -> Annotation? {
            indexPath(of: id).map { pages[$0.page].annotations[$0.item] }
        }

        @discardableResult
        public mutating func add(_ annotation: Annotation, toPage pageID: String) -> Bool {
            guard let p = pages.firstIndex(where: { $0.id == pageID }) else { return false }
            pages[p].annotations.append(annotation)
            renumber()
            return true
        }

        public mutating func update(_ annotation: Annotation) {
            guard let at = indexPath(of: annotation.id) else { return }
            pages[at.page].annotations[at.item] = annotation
            renumber()
        }

        public mutating func remove(_ annotationID: String) {
            guard let at = indexPath(of: annotationID) else { return }
            pages[at.page].annotations.remove(at: at.item)
            renumber()
        }

        /// Moves an annotation up (-1) or down (+1) within its page.
        public mutating func move(_ annotationID: String, by offset: Int) {
            guard let at = indexPath(of: annotationID) else { return }
            let to = at.item + offset
            guard pages[at.page].annotations.indices.contains(to) else { return }
            pages[at.page].annotations.swapAt(at.item, to)
            renumber()
        }

        public mutating func removePage(_ pageID: String) {
            pages.removeAll { $0.id == pageID }
            renumber()
        }
    }

    // MARK: Geometry

    /// Screenshot area for one annotation: the target plus a margin of a quarter of its
    /// size, clamped to the screen. Small targets still get about 1/9 of the screen width
    /// on each side so the crop shows enough surrounding context to recognize the spot.
    public static func cropRect(for bounds: PageInspection.Rect, screenWidth: Int, screenHeight: Int,
                                minMargin: Int? = nil) -> PageInspection.Rect {
        let margin = minMargin ?? max(48, screenWidth / 9)
        let mx = max(margin, bounds.width / 4), my = max(margin, bounds.height / 4)
        let x1 = max(0, bounds.x - mx), y1 = max(0, bounds.y - my)
        let x2 = min(screenWidth, bounds.maxX + mx), y2 = min(screenHeight, bounds.maxY + my)
        guard x2 > x1, y2 > y1 else { return PageInspection.Rect(x: 0, y: 0, width: screenWidth, height: screenHeight) }
        return PageInspection.Rect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
    }

    /// Center of the numbered pin: the target's top-left corner, kept fully on screen.
    public static func pinCenter(for bounds: PageInspection.Rect, radius: Int, screenWidth: Int, screenHeight: Int) -> (x: Int, y: Int) {
        func clamp(_ v: Int, _ hi: Int) -> Int { max(radius, min(v, hi - radius)) }
        return (clamp(bounds.x, screenWidth), clamp(bounds.y, screenHeight))
    }

    public static func union(_ a: PageInspection.Rect, _ b: PageInspection.Rect) -> PageInspection.Rect {
        let x = min(a.x, b.x), y = min(a.y, b.y)
        return PageInspection.Rect(x: x, y: y, width: max(a.maxX, b.maxX) - x, height: max(a.maxY, b.maxY) - y)
    }

    /// Rectangle spanned by two drag points, clamped to the screen.
    public static func region(from a: (x: Int, y: Int), to b: (x: Int, y: Int), screenWidth: Int, screenHeight: Int) -> PageInspection.Rect {
        let x1 = max(0, min(a.x, b.x)), y1 = max(0, min(a.y, b.y))
        let x2 = min(screenWidth, max(a.x, b.x)), y2 = min(screenHeight, max(a.y, b.y))
        return PageInspection.Rect(x: x1, y: y1, width: max(0, x2 - x1), height: max(0, y2 - y1))
    }

    /// Smallest visible view that fully contains the region.
    public static func container(of region: PageInspection.Rect, in nodes: [PageInspection.Node]) -> PageInspection.Node? {
        nodes.filter { n in
            guard n.isVisible, let b = n.bounds else { return false }
            return b.x <= region.x && b.y <= region.y && b.maxX >= region.maxX && b.maxY >= region.maxY
        }.min { $0.bounds!.area < $1.bounds!.area }
    }

    /// Distinct texts and descriptions of visible views lying mostly inside the region.
    public static func texts(in region: PageInspection.Rect, nodes: [PageInspection.Node], limit: Int = 8) -> [String] {
        var result: [String] = []
        for n in nodes where n.isVisible {
            guard let b = n.bounds else { continue }
            let ix = max(0, min(b.maxX, region.maxX) - max(b.x, region.x))
            let iy = max(0, min(b.maxY, region.maxY) - max(b.y, region.y))
            guard b.area > 0, ix * iy * 2 >= b.area else { continue }
            for raw in [n.text, n.contentDescription] {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !result.contains(t) { result.append(t) }
            }
            if result.count >= limit { break }
        }
        return Array(result.prefix(limit))
    }

    /// Finds the view a locator describes in another capture: resource id, text and
    /// class must agree with what the locator has; ancestry and distance break ties.
    public static func bestMatch(for locator: Locator, bounds: PageInspection.Rect?, in nodes: [PageInspection.Node]) -> PageInspection.Node? {
        var best: (score: Int, node: PageInspection.Node)?
        for node in nodes where node.isVisible {
            guard node.className == locator.className || locator.className.isEmpty else { continue }
            var score = 0
            if !locator.resourceID.isEmpty {
                guard node.resourceID == locator.resourceID else { continue }
                score += 100
            }
            if !locator.text.isEmpty {
                if node.text == locator.text { score += 50 } else if locator.resourceID.isEmpty { continue }
            }
            if !locator.contentDescription.isEmpty && node.contentDescription == locator.contentDescription { score += 20 }
            if node.ancestry.map(pathComponent) == locator.ancestry { score += 30 }
            if let bounds, let b = node.bounds {
                if b == bounds { score += 40 }
                score -= min(30, (abs(b.x - bounds.x) + abs(b.y - bounds.y)) / 20)
            }
            guard score > 0 else { continue }
            if best == nil || score > best!.score { best = (score, node) }
        }
        return best?.node
    }

    // MARK: Measured values

    /// Values shown in the inspector for the view, in design units.
    public static func actualProperties(of node: PageInspection.Node, density: Int?,
                                        textColorResources: [String] = [], backgroundResources: [String] = []) -> [Property] {
        func dp(_ px: Int) -> String { density.map { PageInspection.formatPX(px, density: $0) } ?? "\(px)px?" }
        func insets(_ i: PageInspection.Insets) -> String {
            if i.left == i.top && i.top == i.right && i.right == i.bottom { return L("All sides %@dp", dp(i.left)) }
            return L("L %@ T %@ R %@ B %@ dp", dp(i.left), dp(i.top), dp(i.right), dp(i.bottom))
        }
        func color(_ argb: UInt32, _ names: [String]) -> String {
            let hex = PageInspection.hexARGB(argb)
            return names.isEmpty ? hex : L("%@ (%@)", hex, names.prefix(3).joined(separator: L(", ")))
        }
        var result: [Property] = []
        if let b = node.bounds {
            result.append(Property(key: "size", label: L("Width × Height"),
                                   value: L("%@ × %@ dp (%@ × %@ px)", dp(b.width), dp(b.height), b.width, b.height)))
            result.append(Property(key: "position", label: L("Position"), value: "x \(dp(b.x)) y \(dp(b.y)) dp"))
            if let p = node.parent?.bounds, node.hasViewProperties {
                result.append(Property(key: "parentInset", label: L("Inset in Parent"),
                    value: insets(.init(left: b.x - p.x, top: b.y - p.y, right: p.maxX - b.maxX, bottom: p.maxY - b.maxY))))
            }
        }
        if let w = node.layoutWidth, let h = node.layoutHeight {
            func size(_ v: String) -> String {
                switch v {
                case "MATCH_PARENT": return "match_parent"
                case "WRAP_CONTENT": return "wrap_content"
                default: return Int(v).map { dp($0) + "dp" } ?? v
                }
            }
            result.append(Property(key: "layoutParams", label: L("Layout Params"), value: "\(size(w)) × \(size(h))"))
        }
        if let m = node.margins, !m.isZero { result.append(Property(key: "margin", label: L("Margin"), value: insets(m))) }
        if let p = node.padding, !p.isZero { result.append(Property(key: "padding", label: L("Padding"), value: insets(p))) }
        if !node.text.isEmpty { result.append(Property(key: "text", label: L("Text"), value: node.text)) }
        if !node.contentDescription.isEmpty {
            result.append(Property(key: "contentDescription", label: L("Description"), value: node.contentDescription))
        }
        if let sp = node.textSizeSP {
            let style = node.typefaceStyle.flatMap { $0 == "NORMAL" ? nil : $0 }
            result.append(Property(key: "textSize", label: L("Text Size"), value: PageInspection.formatDP(sp) + "sp" + (style.map { " · \($0)" } ?? "")))
        }
        if let c = node.textColor { result.append(Property(key: "textColor", label: L("Text Color"), value: color(c, textColorResources))) }
        if let c = node.backgroundColor, c != 0 {
            result.append(Property(key: "background", label: L("Background"), value: color(c, backgroundResources)))
        }
        if let a = node.alpha, a < 1 { result.append(Property(key: "alpha", label: L("Alpha"), value: PageInspection.formatDP(a * 100) + "%")) }
        if let v = node.visibility, v != "VISIBLE" { result.append(Property(key: "visibility", label: L("Visibility"), value: v)) }
        return result
    }

    // MARK: Export

    public struct ExportOptions: Sendable {
        /// Prefix of image links: `images` in an exported folder, an absolute folder for the clipboard.
        public var imageBase: String
        public var generatedAt: Date
        /// Where the structured data lives; nil means `review.json` next to the Markdown.
        public var dataPath: String?
        public init(imageBase: String = "images", generatedAt: Date = Date(), dataPath: String? = nil) {
            self.imageBase = imageBase; self.generatedAt = generatedAt; self.dataPath = dataPath
        }
    }

    public static func pageImageName(_ index: Int) -> String { "page-\(index + 1).png" }
    public static func annotationImageName(_ number: Int) -> String { "ann-\(number).png" }

    /// `design-review-20261109-Chat`; characters that are unsafe in file names become `-`.
    public static func folderName(for session: Session, date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        let unsafe = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.whitespacesAndNewlines).union(.controlCharacters)
        let title = session.displayTitle.unicodeScalars.map { unsafe.contains($0) ? "-" : String($0) }.joined()
        let collapsed = title.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return "design-review-\(f.string(from: date))" + (collapsed.isEmpty ? "" : "-" + String(collapsed.prefix(40)))
    }

    static func timestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    static func code(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.contains("`") ? "``" + flat + "``" : "`" + flat + "`"
    }

    static func image(_ base: String, _ name: String) -> String {
        let path = base.isEmpty ? name : (base.hasSuffix("/") ? base + name : base + "/" + name)
        return path.replacingOccurrences(of: " ", with: "%20")
    }

    public static var agentInstructions: String {
        L("""
        This document is the result of a visual design review of Android pages. Each annotation describes one UI issue that needs to be fixed.

        **How to locate**: First open the path:line entries under "Source candidates". If there are none, search for the resource-id as `@+id/<id>`, `R.id.<id>` and the ViewBinding property (the camelCase name), then narrow down by text and ancestry. Compose or custom-drawn content has only a region; search for the "Texts in region" and the owning Activity/Fragment.
        **How to fix**: Follow "Expected"; when there is no expected value, fix what the description says. Use dp for sizes and sp for text sizes, and prefer existing `@color/` resources over hard-coded colors. Change only the views the annotation covers; do not adjust other styles along the way.
        **How to verify**: After fixing, rebuild and install the app, reopen the same page, and check each annotation's "Acceptance criteria". If you cannot verify on a device, say what still needs manual checking.
        """)
    }

    public static func markdown(_ session: Session, options: ExportOptions = ExportOptions()) -> String {
        let list = L(", ")
        var out: [String] = []
        out.append("# " + L("Design Review: %@", session.displayTitle))
        out.append("")
        out.append("> " + L("Instructions for the agent"))
        out.append(">")
        for line in agentInstructions.split(separator: "\n", omittingEmptySubsequences: false) {
            out.append(line.isEmpty ? ">" : "> " + line)
        }
        out.append("")
        out.append("## " + L("Environment"))
        out.append("")
        if !session.device.isEmpty { out.append("- " + L("Device: %@", code(session.device))) }
        let densities = Set(session.pages.compactMap(\.density)).sorted()
        if !densities.isEmpty {
            out.append("- " + L("Density: %@", densities.map {
                L("%@ dpi (1dp = %@ px)", $0, PageInspection.formatDP(Double($0) / 160))
            }.joined(separator: list)))
        }
        let packages = session.pages.compactMap(\.package).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if !packages.isEmpty { out.append("- " + L("Package: %@", packages.map(code).joined(separator: list))) }
        if !session.project.isEmpty { out.append("- " + L("Workspace: %@ (source paths are relative to this folder)", code(session.project))) }
        out.append("- " + L("Generated: %@, %@ pages, %@ annotations",
                            timestamp(options.generatedAt), session.pages.count, session.annotationCount))
        if let dataPath = options.dataPath {
            out.append("- " + L("Structured data: %@ (schema `%@`)", code(dataPath), schema))
        } else {
            out.append("- " + L("Structured data: `review.json` in the same folder (schema `%@`)", schema))
        }

        for (index, page) in session.pages.enumerated() {
            out.append("")
            out.append("## " + L("Page %@: %@", index + 1, page.title))
            out.append("")
            if let activity = page.activity { out.append("- " + L("Activity: %@", code(activity))) }
            if let details = page.fragmentDetails {
                out.append("- " + L("Visible Fragments (%@):", details.count))
                if details.isEmpty { out.append("  - " + L("No visible app Fragments")) }
                for fragment in details {
                    var text = code(fragment.name)
                    if !fragment.tag.isEmpty { text += " · tag=" + code(fragment.tag) }
                    if !fragment.viewClass.isEmpty { text += " · " + L("Root View: %@", code(fragment.viewClass)) }
                    if !fragment.viewIDName.isEmpty { text += " · id=" + code(fragment.viewIDName) }
                    text += " · \(fragment.viewWidth) × \(fragment.viewHeight) px"
                    out.append(String(repeating: "  ", count: 1 + min(max(0, fragment.depth), 64)) + "- " + text)
                }
            } else {
                if !page.fragments.isEmpty {
                    out.append("- " + L("Fragment: %@", page.fragments.map(code).joined(separator: L(", "))))
                }
                out.append("- " + L("Fragment hierarchy unavailable (legacy data, read pending or failed); do not infer nesting from the names."))
            }
            out.append("- " + L("Screenshot: %@ × %@ px", page.screenWidth, page.screenHeight)
                       + (page.density.map { L(", %@ dpi", $0) } ?? "")
                       + L(", captured %@", timestamp(page.capturedAt))
                       + (page.layoutSource.isEmpty ? "" : L(", layout from %@", page.layoutSource)))
            for hit in page.sources {
                out.append("- " + L("%@ definition: %@", PageInspection.SearchKind.label(forStored: hit.kind), code("\(hit.path):\(hit.line)")))
            }
            out.append("")
            out.append("![\(L("Page %@", index + 1))](\(image(options.imageBase, pageImageName(index))))")
            if page.annotations.isEmpty {
                out.append("")
                out.append(L("(No annotations on this page)"))
            }
            for a in page.annotations { out.append(contentsOf: [""] + annotationMarkdown(a, options: options)) }
        }
        out.append("")
        return out.joined(separator: "\n")
    }

    static func annotationMarkdown(_ a: Annotation, options: ExportOptions) -> [String] {
        let list = L(", ")
        var out = ["### " + a.title, ""]
        out.append("- " + L("Locate:"))
        let t = a.target
        if let l = t.locator {
            let role = t.kind == .region ? L("Container") : t.kind == .measure ? L("Start View") : L("View")
            out.append(contentsOf: locatorMarkdown(l, role: role))
        } else {
            out.append("  - " + L("Owning Fragment not identified; visible page Fragments are candidates, not confirmed owners."))
        }
        if let o = t.other { out.append(contentsOf: locatorMarkdown(o, role: L("End View"))) }
        out.append("  - " + L("bounds: %@ px", code("[\(t.bounds.x),\(t.bounds.y)][\(t.bounds.maxX),\(t.bounds.maxY)]")))
        if !t.regionTexts.isEmpty { out.append("  - " + L("Texts in region: %@", t.regionTexts.map { code(clip($0, 40)) }.joined(separator: list))) }
        let measured = t.measurements.map { L("%@ %@ dp (%@ px)", $0.label, $0.dp, $0.px) }
        let actual = a.actual.map { p in L("%@: %@", p.key == a.focus ? "**\(p.label)**" : p.label, p.value) } + measured
        if !actual.isEmpty {
            out.append("- " + L("Actual:"))
            out.append(contentsOf: actual.map { "  - " + $0 })
        }
        let expected = a.expected.trimmingCharacters(in: .whitespacesAndNewlines)
        if !expected.isEmpty { out.append("- " + L("Expected: %@", (a.focusProperty.map { "\($0.label) = " } ?? "") + expected)) }
        let comment = a.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !comment.isEmpty {
            out.append("- " + L("Description: %@", comment.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\n  ")))
        }
        out.append("- " + L("Acceptance criteria: %@", a.acceptance))
        out.append("")
        out.append("![#\(a.number)](\(image(options.imageBase, annotationImageName(a.number))))")
        return out
    }

    static func locatorMarkdown(_ l: Locator, role: String) -> [String] {
        var out = ["  - " + L("%@: %@", role, code(l.className.isEmpty ? "?" : l.className))]
        if !l.resourceID.isEmpty { out.append("  - " + L("id: %@", code(l.resourceID))) }
        if !l.text.isEmpty { out.append("  - " + L("Text: %@", code(clip(l.text, 80)))) }
        if !l.contentDescription.isEmpty { out.append("  - " + L("contentDescription: %@", code(clip(l.contentDescription, 80)))) }
        if let f = l.fragment { out.append("  - " + L("Owning Fragment: %@", code(f))) }
        else { out.append("  - " + L("Owning Fragment not identified; visible page Fragments are candidates, not confirmed owners.")) }
        if !l.ancestry.isEmpty { out.append("  - " + L("Ancestry: %@", code(l.ancestry.suffix(6).joined(separator: " > ")))) }
        if !l.sources.isEmpty {
            out.append("  - " + L("Source candidates:"))
            out.append(contentsOf: l.sources.map {
                "    - \(code("\($0.path):\($0.line)")) " + L("%@: %@", PageInspection.SearchKind.label(forStored: $0.kind), code(clip($0.preview, 100)))
            })
        }
        return out
    }
    /// `review.json`: the session plus image paths and acceptance criteria per annotation.
    /// Legacy annotation metadata remains in the schema for compatibility.
    public static func exportJSON(_ session: Session, options: ExportOptions = ExportOptions()) throws -> Data {
        struct ExportAnnotation: Encodable {
            let annotation: Annotation
            let image: String
            func encode(to encoder: Encoder) throws {
                try annotation.encode(to: encoder)
                var c = encoder.container(keyedBy: Key.self)
                try c.encode(image, forKey: .image)
                try c.encode(annotation.title, forKey: .title)
                try c.encode(annotation.acceptance, forKey: .acceptance)
            }
            enum Key: String, CodingKey { case image, title, acceptance }
        }
        struct ExportPage: Encodable {
            let page: Page
            let image: String
            let annotations: [ExportAnnotation]
            func encode(to encoder: Encoder) throws {
                try page.encode(to: encoder)
                var c = encoder.container(keyedBy: Key.self)
                try c.encode(image, forKey: .image)
                try c.encode(annotations, forKey: .annotations)
            }
            enum Key: String, CodingKey { case image, annotations }
        }
        struct ExportSession: Encodable {
            let session: Session
            let pages: [ExportPage]
            let instructions: String
            let generatedAt: Date
            func encode(to encoder: Encoder) throws {
                try session.encode(to: encoder)
                var c = encoder.container(keyedBy: Key.self)
                try c.encode(pages, forKey: .pages)
                try c.encode(instructions, forKey: .instructions)
                try c.encode(generatedAt, forKey: .generatedAt)
            }
            enum Key: String, CodingKey { case pages, instructions, generatedAt }
        }
        let pages = session.pages.enumerated().map { index, page in
            ExportPage(page: page, image: image(options.imageBase, pageImageName(index)),
                       annotations: page.annotations.map {
                           ExportAnnotation(annotation: $0, image: image(options.imageBase, annotationImageName($0.number)))
                       })
        }
        return try encoder().encode(ExportSession(session: session, pages: pages, instructions: agentInstructions,
                                                  generatedAt: options.generatedAt))
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Reads a saved session or an exported `review.json`; extra export fields are ignored.
    public static func decodeSession(_ data: Data) throws -> Session {
        try decoder().decode(Session.self, from: data)
    }
}
