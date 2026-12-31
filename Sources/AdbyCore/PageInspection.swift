import Foundation

/// Data model and parsers for the page inspector: a device screenshot plus the
/// UI tree from `android layout` (Android CLI) or `uiautomator dump`.
public enum PageInspection {
    public struct Rect: Equatable, Hashable, Sendable, Codable {
        public let x: Int, y: Int, width: Int, height: Int
        public init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
        public var maxX: Int { x + width }
        public var maxY: Int { y + height }
        public var area: Int { width * height }
        public func contains(x px: Int, y py: Int) -> Bool { px >= x && px < maxX && py >= y && py < maxY }
        /// True when `other` lies entirely inside this rectangle.
        public func contains(_ other: Rect) -> Bool {
            other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
        }

        /// Allow for system bars and insets, but keep full-width rows selectable.
        fileprivate func coversPage(_ page: Rect) -> Bool {
            width >= page.width - page.width / 5 && height >= page.height - page.height / 5
        }

        /// Parses `[x1,y1][x2,y2]`.
        public static func parse(_ text: String) -> Rect? {
            let numbers = text.split(whereSeparator: { !$0.isNumber && $0 != "-" }).compactMap { Int($0) }
            guard numbers.count == 4 else { return nil }
            return Rect(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0], height: numbers[3] - numbers[1])
        }
    }

    /// Where a node's rectangle comes from. The inspector must not mix these:
    /// a layout box answers design questions, an accessibility box only reports
    /// the region the accessibility tree exposes for the node.
    public enum BoundsKind: String, Equatable, Sendable, Codable {
        /// Estimated from screenshot pixels: tighter than an accessibility box,
        /// but still not a layout value.
        case layout, accessibility, visualEstimate, manual, unknown
    }

    /// Whether the captured rectangle is the full layout box or already clipped by
    /// a scroll container. Accessibility dumps do not state this reliably.
    public enum BoundsCompleteness: String, Equatable, Sendable, Codable {
        case full, clipped, unknown
    }

    /// What the captured page actually contains. `mixed` means both a visible
    /// Compose host and business content outside it.
    public enum PageKind: String, Equatable, Sendable, Codable {
        case xml, composeLayout, composeSemantics, composeHostOnly, mixed, unconfirmed
    }

    /// Geometric relation between two selected rectangles.
    public enum RectRelation: String, Equatable, Sendable, Codable {
        case separate, touching, overlapping, contains, equal
    }

    /// Whether the screenshot changed while the layout was being read.
    public enum CaptureStability: String, Equatable, Sendable, Codable {
        case stable, changed, unknown
    }

    public struct CoordinateSpace: Equatable, Sendable, Codable {
        /// Display and rotation metadata are optional on legacy captures.
        public var displayID: Int?
        public var width: Int
        public var height: Int
        public var rotation: Int?
        public var density: Int?
        /// Screenshot pixels, which may differ from the display size after scaling.
        public var screenshotWidth: Int?
        public var screenshotHeight: Int?
        public var fontScale: Double?
        public init(displayID: Int? = nil, width: Int, height: Int, rotation: Int? = nil, density: Int? = nil,
                    screenshotWidth: Int? = nil, screenshotHeight: Int? = nil, fontScale: Double? = nil) {
            self.displayID = displayID; self.width = width; self.height = height
            self.rotation = rotation; self.density = density
            self.screenshotWidth = screenshotWidth; self.screenshotHeight = screenshotHeight
            self.fontScale = fontScale
        }
    }

    public final class Node: Identifiable {
        public let id: Int
        public let className: String
        public let resourceID: String
        public let text: String
        public let contentDescription: String
        public let bounds: Rect?
        public let hidden: Bool
        public let depth: Int
        /// `identityHashCode` in hex, as printed after `@` / `{` by View.toString(); only from JDWP dumps.
        public let viewHash: String
        /// Raw ViewDebug properties such as `layout:layout_leftMargin`; only from JDWP dumps.
        public let properties: [String: String]
        public let boundsKind: BoundsKind?
        public let isAccessibilityActionable: Bool
        fileprivate let accessibilityPackage: String
        fileprivate let reportedTag: String
        /// Optional snapshot clue, kept separate from JDWP View properties.
        public var sourceTag: String {
            [reportedTag, properties["testTag"] ?? "", properties["getTag()"] ?? "",
             properties["mTag"] ?? "", resourceID.contains("/") ? "" : resourceID]
                .first { !$0.isEmpty && $0 != "null" } ?? ""
        }
        public private(set) weak var parent: Node?
        public private(set) var children: [Node] = []

        init(id: Int, className: String, resourceID: String, text: String, contentDescription: String,
             bounds: Rect?, hidden: Bool, depth: Int, viewHash: String = "", properties: [String: String] = [:],
             reportedTag: String = "", accessibilityPackage: String = "",
             boundsKind: BoundsKind? = nil, isAccessibilityActionable: Bool = false) {
            self.id = id; self.className = className; self.resourceID = resourceID; self.text = text
            self.contentDescription = contentDescription; self.bounds = bounds; self.hidden = hidden; self.depth = depth
            self.viewHash = viewHash; self.properties = properties
            self.reportedTag = reportedTag
            self.accessibilityPackage = accessibilityPackage
            self.boundsKind = boundsKind
            self.isAccessibilityActionable = isAccessibilityActionable
        }

        func add(_ child: Node) { child.parent = self; children.append(child) }

        public var simpleClassName: String { className.split(separator: ".").last.map(String.init) ?? className }
        /// `com.app:id/tv_title` -> `tv_title`.
        public var idName: String {
            guard let slash = resourceID.lastIndex(of: "/") else { return resourceID }
            return String(resourceID[resourceID.index(after: slash)...])
        }
        public var isVisible: Bool {
            guard !hidden, let bounds else { return false }
            return bounds.width > 0 && bounds.height > 0
        }
        fileprivate var isSystemBarBackground: Bool {
            // ViewDebug reports framework IDs in the app's namespace.
            className == "android.view.View" && (parent?.simpleClassName == "DecorView" || resourceID.hasPrefix("android:id/"))
                && (idName == "statusBarBackground" || idName == "navigationBarBackground")
        }
        /// Root first.
        public var ancestry: [Node] {
            var chain: [Node] = []
            var current: Node? = self
            while let node = current { chain.append(node); current = node.parent }
            return chain.reversed()
        }
    }

    public struct Window: Identifiable {
        public let id: Int
        public let title: String
        /// `APPLICATION`, `SYSTEM`, `INPUT_METHOD`, ... (`APPLICATION` for uiautomator dumps).
        public let type: String
        /// Higher layers are drawn on top.
        public let layer: Int
        public let roots: [Node]
        public var isApplication: Bool { type == "APPLICATION" }
        fileprivate var pageBounds: Rect? {
            roots.filter(\.isVisible).compactMap(\.bounds).max { $0.area < $1.area }
        }
        public var allNodes: [Node] {
            var result: [Node] = []
            func walk(_ n: Node) { result.append(n); n.children.forEach(walk) }
            roots.forEach(walk)
            return result
        }
    }

    public struct Snapshot {
        public let windows: [Window]
        /// Metadata is filled by the capture pipeline; parsers only know the
        /// rectangle source. Defaults keep unsupported or legacy paths unknown.
        public var boundsKind: BoundsKind
        public var boundsCompleteness: BoundsCompleteness
        public var pageKind: PageKind
        public var backend: String
        public var captureID: String
        public var capturedAt: Date?
        public var coordinateSpace: CoordinateSpace?
        public var captureStability: CaptureStability

        public init(windows: [Window], boundsKind: BoundsKind = .unknown,
                    boundsCompleteness: BoundsCompleteness = .unknown, pageKind: PageKind = .unconfirmed,
                    backend: String = "", captureID: String = "", capturedAt: Date? = nil,
                    coordinateSpace: CoordinateSpace? = nil, captureStability: CaptureStability = .unknown) {
            self.windows = windows
            self.boundsKind = boundsKind
            self.boundsCompleteness = boundsCompleteness
            self.pageKind = pageKind
            self.backend = backend
            self.captureID = captureID
            self.capturedAt = capturedAt
            self.coordinateSpace = coordinateSpace
            self.captureStability = captureStability
        }

        public var hasVisibleComposeHost: Bool {
            nodes(applicationOnly: true).contains(where: Self.isVisibleComposeHost)
        }

        private static func isVisibleComposeHost(_ node: Node) -> Bool {
            node.isVisible && node.className == "androidx.compose.ui.platform.AndroidComposeView"
        }

        /// Classifies a capture from the native tree and the optional accessibility
        /// tree. Package/Activity and capture history are deliberately not inputs.
        public static func classifyPage(native: Snapshot?, accessibility: Snapshot?, package: String) -> PageKind {
            guard let native else { return .unconfirmed }
            let visible = native.nodes(applicationOnly: true)
            let hosts = visible.filter(Self.isVisibleComposeHost)
            guard !hosts.isEmpty else { return .xml }
            if Self.hasNonComposeContent(visible, hosts: hosts) { return .mixed }
            if let accessibility, native.prefersComposeAccessibility(accessibility, package: package) {
                return .composeSemantics
            }
            return .composeHostOnly
        }

        private static func hasNonComposeContent(_ nodes: [Node], hosts: [Node]) -> Bool {
            // A native sibling can be drawn entirely over a Compose surface.
            // Geometry alone cannot tell a sibling from a host wrapper.
            let wrappers = Set(hosts.flatMap(\.ancestry).map(\.id))
            let hostIDs = Set(hosts.map(\.id))
            let containers: Set<String> = [
                "android.view.View", "android.view.ViewGroup", "android.widget.FrameLayout",
                "android.widget.LinearLayout", "android.widget.RelativeLayout", "android.widget.ScrollView",
                "androidx.compose.ui.platform.ComposeView"
            ]
            return nodes.contains { node in
                guard node.isVisible, !node.isSystemBarBackground, !wrappers.contains(node.id),
                      !node.ancestry.contains(where: { hostIDs.contains($0.id) }) else { return false }
                if !node.idName.isEmpty || !node.text.isEmpty || !node.contentDescription.isEmpty { return true }
                return !containers.contains(node.className)
            }
        }

        /// A successful ViewDebug dump can expose only the Compose host. Prefer
        /// accessibility only if it adds smaller targets inside a visible host.
        public func prefersComposeAccessibility(_ accessibility: Snapshot, package: String) -> Bool {
            let native = nodes(applicationOnly: true)
            let hosts = native.filter(Self.isVisibleComposeHost).compactMap(\.bounds)
            guard !hosts.isEmpty else { return false }
            let nativeBounds = Set(native.filter(\.isVisible).compactMap(\.bounds))
            return accessibility.nodes(applicationOnly: true).contains { node in
                guard node.isVisible, let bounds = node.bounds, !nativeBounds.contains(bounds),
                      node.accessibilityPackage.isEmpty || node.accessibilityPackage == package else { return false }
                return hosts.contains { host in
                    bounds.x >= host.x && bounds.y >= host.y
                        && bounds.maxX <= host.maxX && bounds.maxY <= host.maxY
                }
            }
        }

        /// Splices semantics into a copy of the mixed View tree. Ambiguous
        /// overlapping hosts are skipped because accessibility window IDs and
        /// ViewDebug window IDs are unrelated.
        public func mergingComposeSemantics(_ accessibility: Snapshot, package: String) -> Snapshot {
            let native = nodes(applicationOnly: false)
            // JDWP can retain a stopped Activity with the same bounds as the
            // foreground one. Keep it in the snapshot, but exclude it from matching.
            let nativeWindows = windows.filter { window in
                window.isApplication && window.roots.contains { !$0.hidden }
            }
            let accessibilityWindows = accessibility.windows.filter(\.isApplication)
            let nativeByBounds = Dictionary(grouping: native.filter(\.isVisible), by: \.bounds)
            var nextID = (native.map(\.id).max() ?? -1) + 1
            var grafts: [Int: [Node]] = [:]

            func graft(_ node: Node, under parent: Node?, hosts: [Node]) {
                guard !node.hidden,
                      node.accessibilityPackage.isEmpty || node.accessibilityPackage == package else { return }
                var attachment = parent
                var attachmentHosts = hosts
                if let bounds = node.bounds, node.isVisible {
                    let owners = hosts.filter { $0.bounds?.contains(bounds) == true }
                    if owners.count == 1, let host = owners.first,
                       node.className != host.className,
                       !(nativeByBounds[bounds] ?? []).contains(where: {
                           $0.className == node.className || (!$0.resourceID.isEmpty && $0.resourceID == node.resourceID)
                       }) {
                        let owner = parent ?? host
                        let copy = Node(id: nextID, className: node.className, resourceID: node.resourceID,
                                        text: node.text, contentDescription: node.contentDescription,
                                        bounds: bounds, hidden: false, depth: owner.depth + 1,
                                        reportedTag: node.reportedTag, accessibilityPackage: node.accessibilityPackage,
                                        boundsKind: .accessibility, isAccessibilityActionable: node.isAccessibilityActionable)
                        nextID += 1
                        if let parent { parent.add(copy) } else { grafts[host.id, default: []].append(copy) }
                        attachment = copy
                        attachmentHosts = [host]
                    }
                }
                node.children.forEach { graft($0, under: attachment, hosts: attachmentHosts) }
            }

            for window in accessibilityWindows {
                let matching: [Window]
                if accessibilityWindows.count == 1, nativeWindows.count == 1 {
                    matching = nativeWindows
                } else {
                    let titles = nativeWindows.filter { !$0.title.isEmpty && $0.title == window.title }
                    let rootBounds = Set(window.roots.compactMap(\.bounds))
                    matching = titles.isEmpty ? nativeWindows.filter {
                        $0.roots.contains { !$0.hidden && $0.bounds.map(rootBounds.contains) == true }
                    } : titles
                }
                guard matching.count == 1, let owner = matching.first else { continue }
                let hosts = owner.allNodes.filter(Self.isVisibleComposeHost)
                guard !hosts.isEmpty else { continue }
                window.roots.forEach { graft($0, under: nil, hosts: hosts) }
            }

            func copyNative(_ node: Node) -> Node {
                let copy = Node(id: node.id, className: node.className, resourceID: node.resourceID,
                                text: node.text, contentDescription: node.contentDescription,
                                bounds: node.bounds, hidden: node.hidden, depth: node.depth,
                                viewHash: node.viewHash, properties: node.properties, reportedTag: node.reportedTag,
                                boundsKind: node.boundsKind)
                node.children.map(copyNative).forEach(copy.add)
                grafts[node.id]?.forEach(copy.add)
                return copy
            }

            let merged = windows.map {
                Window(id: $0.id, title: $0.title, type: $0.type, layer: $0.layer, roots: $0.roots.map(copyNative))
            }
            return Snapshot(windows: merged, boundsKind: boundsKind, boundsCompleteness: boundsCompleteness,
                            pageKind: .mixed, backend: backend, captureID: captureID, capturedAt: capturedAt,
                            coordinateSpace: accessibility.coordinateSpace ?? coordinateSpace, captureStability: captureStability)
        }

        public func nodes(applicationOnly: Bool) -> [Node] {
            windows.filter { !applicationOnly || $0.isApplication }.flatMap(\.allNodes)
        }

        /// A successful dump can contain only wrappers around one drawing surface.
        /// System bars and targets from another app do not add inspectable content.
        public func hasLocalTargets(package: String = "") -> Bool {
            windows.contains { window in
                guard window.isApplication else { return false }
                let page = window.pageBounds
                return window.allNodes.contains { node in
                    guard node.isVisible, let bounds = node.bounds,
                          package.isEmpty || node.accessibilityPackage.isEmpty || node.accessibilityPackage == package,
                          !node.isSystemBarBackground else { return false }
                    guard let page else { return true }
                    return !bounds.coversPage(page) && PageInspection.intersection(bounds, page) != nil
                }
            }
        }

        /// Stay in the topmost window. Within it, prefer local controls over
        /// page-sized layers, retaining front-to-back order in each group.
        public func candidates(x: Int, y: Int, applicationOnly: Bool,
                               contentBounds: (Node) -> Rect? = { _ in nil }) -> [Node] {
            let ordered = windows.filter { !applicationOnly || $0.isApplication }.sorted { $0.layer > $1.layer }
            for window in ordered {
                let page = window.pageBounds
                var direct: [Node] = [], padding: [Node] = [], containers: [Node] = []
                for node in window.allNodes.reversed() {
                    guard node.isVisible, let bounds = node.bounds, bounds.contains(x: x, y: y) else { continue }
                    if let page, bounds.coversPage(page) {
                        containers.append(node)
                    } else if contentBounds(node)?.contains(x: x, y: y) == false {
                        padding.append(node)
                    } else {
                        direct.append(node)
                    }
                }
                if !direct.isEmpty { return direct + containers + padding }
                if !padding.isEmpty || !containers.isEmpty { return padding + containers }
            }
            return []
        }

        /// The innermost visible node under the point, searching the topmost window first.
        public func hitTest(x: Int, y: Int, applicationOnly: Bool) -> Node? {
            candidates(x: x, y: y, applicationOnly: applicationOnly).first
        }
    }

    // MARK: Android CLI `android layout --full` JSON

    public static func parseAndroidCLILayout(_ data: Data, isCancelled: () -> Bool = { false }) throws -> Snapshot {
        if isCancelled() { throw CancellationError() }
        guard let windows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ParseError(L("android layout output is not an array of windows"))
        }
        var nextID = 0
        func makeNode(_ dict: [String: Any], depth: Int) throws -> Node {
            if isCancelled() { throw CancellationError() }
            let node = Node(id: nextID,
                className: dict["class"] as? String ?? "",
                resourceID: dict["resource-id"] as? String ?? "",
                text: dict["text"] as? String ?? "",
                contentDescription: dict["content-desc"] as? String ?? "",
                bounds: (dict["bounds"] as? String).flatMap(Rect.parse),
                hidden: (dict["hidden"] as? Bool ?? false) || (dict["off-screen"] as? Bool ?? false),
                depth: depth, reportedTag: dict["testTag"] as? String ?? dict["test-tag"] as? String ?? "",
                accessibilityPackage: dict["package"] as? String ?? dict["package-name"] as? String ?? "",
                isAccessibilityActionable: ["clickable", "long-clickable", "checkable"].contains {
                    dict[$0] as? Bool == true
                })
            nextID += 1
            for child in dict["children"] as? [[String: Any]] ?? [] { node.add(try makeNode(child, depth: depth + 1)) }
            return node
        }
        let parsed = try windows.enumerated().map { index, window in
            Window(id: index, title: window["window-title"] as? String ?? "",
                   type: window["type"] as? String ?? "APPLICATION",
                   layer: window["layer"] as? Int ?? 0,
                   roots: try (window["content"] as? [[String: Any]] ?? []).map { try makeNode($0, depth: 0) })
        }
        return Snapshot(windows: parsed, boundsKind: .accessibility)
    }

    // MARK: `uiautomator dump` XML

    public static func parseUIAutomatorDump(_ text: String, isCancelled: @escaping () -> Bool = { false }) throws -> Snapshot {
        if isCancelled() { throw CancellationError() }
        // `exec-out uiautomator dump /dev/tty` appends a status line after the XML.
        guard let start = text.range(of: "<?xml") ?? text.range(of: "<hierarchy"),
              let end = text.range(of: "</hierarchy>", options: .backwards) else {
            throw ParseError(L("No <hierarchy> in uiautomator output: %@", String(text.prefix(160))))
        }
        let xml = String(text[start.lowerBound..<end.upperBound])
        let delegate = UIAutomatorDelegate()
        delegate.isCancelled = isCancelled
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = delegate
        guard parser.parse() else {
            throw ParseError(L("Failed to parse uiautomator XML: %@", parser.parserError?.localizedDescription ?? L("Unknown error")))
        }
        return Snapshot(windows: [Window(id: 0, title: "", type: "APPLICATION", layer: 0, roots: delegate.roots)],
                        boundsKind: .accessibility,
                        coordinateSpace: delegate.rotation.map { CoordinateSpace(width: 0, height: 0, rotation: $0) })
    }

    private final class UIAutomatorDelegate: NSObject, XMLParserDelegate {
        var roots: [Node] = []
        var rotation: Int?
        private var stack: [Node] = []
        private var nextID = 0
        var isCancelled: () -> Bool = { false }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            if isCancelled() { parser.abortParsing(); return }
            if name == "hierarchy" {
                rotation = a["rotation"].flatMap(Int.init).flatMap { (0...3).contains($0) ? $0 : nil }
            }
            guard name == "node" else { return }
            let node = Node(id: nextID, className: a["class"] ?? "", resourceID: a["resource-id"] ?? "",
                            text: a["text"] ?? "", contentDescription: a["content-desc"] ?? "",
                            bounds: a["bounds"].flatMap(Rect.parse),
                            hidden: a["visible-to-user"] == "false", depth: stack.count,
                            reportedTag: a["test-tag"] ?? "", accessibilityPackage: a["package"] ?? "",
                            isAccessibilityActionable: ["clickable", "long-clickable", "checkable"].contains {
                                a[$0] == "true"
                            })
            nextID += 1
            if let parent = stack.last { parent.add(node) } else { roots.append(node) }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if isCancelled() { parser.abortParsing(); return }
            if name == "node", !stack.isEmpty { stack.removeLast() }
        }
    }

    public struct ParseError: Error, LocalizedError {
        public let message: String
        init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    // MARK: Page identity

    public struct ActivityName: Equatable, Sendable {
        public let package: String
        /// Fully qualified, with a leading `.` expanded.
        public let className: String
        public var simpleName: String { className.split(separator: ".").last.map(String.init) ?? className }
    }

    /// Reads `topResumedActivity=ActivityRecord{… u0 pkg/.Cls t12}` (Android 10+)
    /// or `mResumedActivity: …` (older) from `dumpsys activity activities`.
    public static func parseResumedActivity(_ output: String) -> ActivityName? {
        let lines = output.split(whereSeparator: \.isNewline)
        let preferred = lines.first { $0.contains("topResumedActivity") }
            ?? lines.first { $0.contains("mResumedActivity") || $0.contains("ResumedActivity:") }
        guard let line = preferred else { return nil }
        for token in line.split(separator: " ") where token.contains("/") {
            let parts = token.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0].contains(".") else { continue }
            let cls = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "}"))
            return ActivityName(package: parts[0], className: cls.hasPrefix(".") ? parts[0] + cls : cls)
        }
        return nil
    }

    /// Framework fragments that every AndroidX / Glide app has; they never identify a page.
    static let noiseFragments: Set<String> = ["ReportFragment", "SupportRequestManagerFragment", "RequestManagerFragment"]

    // MARK: Visible fragments

    public struct FragmentInfo: Equatable, Sendable {
        public let name: String
        public let tag: String
        /// Nesting level: 0 for fragments of the activity, 1 for their children, ...
        public let depth: Int
        /// Root view of the fragment as printed by `View.toString()`.
        public let viewClass: String
        /// Hash from `mView=Cls{hash …}`, equal to `Node.viewHash` of the same view.
        public let viewHash: String
        public let viewIDName: String
        public let viewWidth: Int
        public let viewHeight: Int
    }

    /// Fragments of the given activity that are actually on screen: RESUMED, not
    /// hidden, root view VISIBLE with a non-zero size, and every ancestor fragment
    /// also on screen. Pages kept alive by ViewPager or hidden tabs are dropped.
    public static func parseVisibleFragments(dumpsysTop output: String, activity: ActivityName,
                                             isCancelled: () -> Bool = { false }) -> [FragmentInfo] {
        final class Entry {
            let key: String, name: String, tag: String, indent: Int
            var parent: Entry?
            var state: Int?
            var legacy = false
            var hidden = false
            var viewVisible = false
            var viewClass = "", viewID = "", viewHash = ""
            var width = 0, height = 0
            init(key: String, name: String, tag: String, indent: Int) {
                self.key = key; self.name = name; self.tag = tag; self.indent = indent
            }
            var depth: Int { parent.map { $0.depth + 1 } ?? 0 }
        }
        var entries: [String: Entry] = [:]
        var order: [Entry] = []
        var stack: [(indent: Int, entry: Entry)] = []
        var inSection = false

        for raw in output.split(whereSeparator: \.isNewline) {
            if isCancelled() { return [] }
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix { $0 == " " }.count
            if trimmed.hasPrefix("TASK ") { inSection = false; stack = []; continue }
            if trimmed.hasPrefix("ACTIVITY ") && indent <= 2 {
                let component = trimmed.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let parts = component.split(separator: "/", maxSplits: 1).map(String.init)
                let cls = parts.count == 2 ? (parts[1].hasPrefix(".") ? parts[0] + parts[1] : parts[1]) : ""
                inSection = parts.first == activity.package && cls == activity.className
                stack = []
                continue
            }
            guard inSection else { continue }
            while let top = stack.last, top.indent >= indent { stack.removeLast() }

            // "#0: Name{hash} …" in Added lists, bare "Name{hash} (uuid tag=…)" in AndroidX Active lists.
            var rest = Substring(trimmed)
            if rest.hasPrefix("#"), let colon = rest.firstIndex(of: ":") {
                rest = rest[rest.index(after: colon)...].drop { $0 == " " }
            }
            if let brace = rest.firstIndex(of: "{"), brace != rest.startIndex,
               rest[..<brace].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" || $0 == "." }),
               !rest[..<brace].hasSuffix("FragmentManager"), !rest[..<brace].contains("HostCallbacks") {
                let name = String(rest[..<brace])
                let hash = rest[rest.index(after: brace)...].prefix { $0 != "}" && $0 != " " }
                let key = name + "{" + hash
                var tag = ""
                if let range = rest.range(of: "tag=") {
                    tag = String(rest[range.upperBound...].prefix { $0 != ")" && $0 != "}" && $0 != " " })
                }
                let entry = entries[key] ?? {
                    let e = Entry(key: key, name: name, tag: tag, indent: indent)
                    entries[key] = e
                    order.append(e)
                    return e
                }()
                // The detailed listing nests child managers inside their parent fragment.
                if entry.parent == nil, let owner = stack.last(where: { $0.entry !== entry })?.entry { entry.parent = owner }
                stack.append((indent, entry))
                continue
            }
            guard let current = stack.last?.entry else { continue }
            if trimmed.hasPrefix("mState=") {
                current.state = Int(trimmed.dropFirst(7).prefix { $0.isNumber || $0 == "-" })
                current.legacy = trimmed.contains("mIndex=")
            } else if trimmed.hasPrefix("mHidden=") {
                current.hidden = trimmed.hasPrefix("mHidden=true")
            } else if trimmed.hasPrefix("mView="), current.viewClass.isEmpty {
                let value = trimmed.dropFirst(6)
                guard let brace = value.firstIndex(of: "{") else { continue }
                current.viewClass = String(value[..<brace])
                let fields = value[value.index(after: brace)...].replacingOccurrences(of: "}", with: "").split(separator: " ")
                current.viewHash = fields.first.map(String.init) ?? ""
                current.viewVisible = fields.count > 1 && fields[1].hasPrefix("V")
                if let bounds = fields.first(where: { $0.contains(",") && $0.contains("-") }) {
                    let n = bounds.split(whereSeparator: { $0 == "," || $0 == "-" }).compactMap { Int($0) }
                    if n.count == 4 { current.width = n[2] - n[0]; current.height = n[3] - n[1] }
                }
                if let id = fields.first(where: { $0.contains(":id/") }) {
                    current.viewID = String(id.split(separator: "/").last ?? "")
                }
            }
        }

        // RESUMED is 7 in AndroidX Fragment 1.3+, 4 before that, 5 for android.app.Fragment;
        // the resumed activity's foreground fragments carry the highest state seen.
        let resumedAndroidX = order.filter { !$0.legacy }.compactMap(\.state).max()
        let resumedLegacy = order.filter(\.legacy).compactMap(\.state).max()
        func onScreen(_ e: Entry) -> Bool {
            guard let state = e.state, state == (e.legacy ? resumedLegacy : resumedAndroidX),
                  !e.hidden, e.viewVisible, e.width > 0, e.height > 0 else { return false }
            return e.parent.map(onScreen) ?? true
        }
        return order.filter { !noiseFragments.contains($0.name) && onScreen($0) }.map {
            FragmentInfo(name: $0.name, tag: $0.tag, depth: $0.depth, viewClass: $0.viewClass,
                         viewHash: $0.viewHash, viewIDName: $0.viewID, viewWidth: $0.width, viewHeight: $0.height)
        }
    }

    /// The innermost visible fragment whose root view is among the node's ancestors,
    /// matched by size, id and class (dumpsys bounds are parent-relative, sizes are not).
    /// The accessibility tree reports ViewGroup subclasses outside the framework, such as
    /// ConstraintLayout, as `android.view.ViewGroup`, so that class matches any root view.
    public static func owningFragment(of node: Node, in fragments: [FragmentInfo]) -> FragmentInfo? {
        if !node.viewHash.isEmpty {
            for ancestor in node.ancestry.reversed() {
                if let exact = fragments.first(where: { !$0.viewHash.isEmpty && $0.viewHash == ancestor.viewHash }) { return exact }
            }
        }
        for ancestor in node.ancestry.reversed() {
            guard let b = ancestor.bounds else { continue }
            let candidates = fragments.filter {
                $0.viewWidth == b.width && $0.viewHeight == b.height &&
                    ($0.viewIDName.isEmpty || $0.viewIDName == ancestor.idName) &&
                    ($0.viewClass == ancestor.className || ancestor.className == "android.view.ViewGroup")
            }
            if let best = candidates.max(by: { $0.depth < $1.depth }) { return best }
        }
        return nil
    }

    /// `adb shell wm density`; an override density wins over the physical one.
    public static func parseDensity(_ output: String) -> Int? {
        var physical: Int?
        var override: Int?
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let value = Int(parts[1].trimmingCharacters(in: .whitespaces)), value > 0 else { continue }
            if parts[0].lowercased().contains("override") { override = value } else { physical = value }
        }
        return override ?? physical
    }

    public struct DisplaySize: Equatable, Sendable {
        public let width: Int
        public let height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
        /// Rotation is not captured separately, so either orientation matches a screenshot.
        public func matchesScreenshot(width: Int, height: Int) -> Bool {
            (self.width == width && self.height == height) || (self.width == height && self.height == width)
        }
    }

    /// `adb shell wm size`; an override size wins over the physical one.
    public static func parseDisplaySize(_ output: String) -> DisplaySize? {
        var physical: DisplaySize?
        var override: DisplaySize?
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let numbers = parts[1].split(whereSeparator: { $0 == "x" || $0 == "X" }).compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count == 2, numbers[0] > 0, numbers[1] > 0 else { continue }
            let size = DisplaySize(width: numbers[0], height: numbers[1])
            if parts[0].lowercased().contains("override") { override = size } else { physical = size }
        }
        return override ?? physical
    }

    public static func dp(_ px: Int, density: Int) -> Double {
        guard density > 0 else { return Double(px) }
        return Double(px) * 160 / Double(density)
    }

    /// Pixel lengths in dp. Resources are converted with rounding (sizes) or truncation
    /// (offsets), so a px value that some whole dp produces is shown as that whole dp;
    /// anything else (match_parent, weights, wrap_content, sums) keeps one decimal.
    public static func formatPX(_ px: Int, density: Int) -> String {
        guard density > 0 else { return String(px) }
        if px < 0 { return "-" + formatPX(-px, density: density) }
        let exact = dp(px, density: density)
        for n in [exact.rounded(.down), exact.rounded(.up)] {
            let scaled = n * Double(density) / 160
            if Int((scaled + 0.5).rounded(.down)) == px || Int(scaled) == px { return String(Int(n)) }
        }
        return formatDP(exact)
    }

    /// `12`, `12.5`: drops a trailing `.0` so values read like a design spec.
    public static func formatDP(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }

    // MARK: Color resources

    public struct ColorResource: Equatable, Sendable {
        public let name: String
        /// ARGB; nil when the value is a reference that could not be resolved.
        public let argb: UInt32?
        /// Literal value as written, e.g. `#FF5A5F` or `@color/brand`.
        public let rawValue: String
        public let path: String
        public let line: Int
        /// Resource folder such as `values` or `values-night`; `Kotlin` for Compose colors.
        public let qualifier: String
        public var hex: String { argb.map { String(format: "#%08X", $0) } ?? rawValue }
        public var locationKey: String { path + ":" + String(line) + ":" + name }
    }

    public struct ColorMatch: Equatable, Sendable {
        public let resource: ColorResource
        /// Largest per-channel difference to the picked color, 0 = exact.
        public let distance: Int
    }

    /// One resource name with every place it is defined, e.g. the same
    /// `@color/x` in two feature modules or in `values` and `values-night`.
    public struct ColorGroup: Equatable, Sendable {
        /// `@color/name` for XML resources, the bare name for Kotlin colors.
        public let displayName: String
        /// Closest match among the definitions.
        public let distance: Int
        public let resources: [ColorResource]
    }

    /// Groups matches by resource name, keeping the order of the first match of each name.
    public static func groupColorMatches(_ matches: [ColorMatch]) -> [ColorGroup] {
        var order: [String] = []
        var byName: [String: (distance: Int, resources: [ColorResource])] = [:]
        for match in matches {
            let r = match.resource
            let key = (r.qualifier == "Kotlin" ? "" : "@color/") + r.name
            if byName[key] == nil { order.append(key); byName[key] = (match.distance, []) }
            guard !byName[key]!.resources.contains(where: { $0.locationKey == r.locationKey }) else { continue }
            byName[key]!.resources.append(r)
            byName[key]!.distance = min(byName[key]!.distance, match.distance)
        }
        return order.map { ColorGroup(displayName: $0, distance: byName[$0]!.distance, resources: byName[$0]!.resources) }
    }

    /// Module folder of a source file: the folders between its root and `src/`
    /// (`feature/chat/impl`). Files under an extra root (any but the first) are
    /// prefixed with that root's folder name (`shared-ui/uikit`). A file directly
    /// in a root's `src/` gets the root's folder name.
    public static func moduleName(path: String, roots: [String]) -> String {
        for (index, root) in roots.enumerated() where !root.isEmpty && path.hasPrefix(root + "/") {
            let parts = path.dropFirst(root.count + 1).split(separator: "/").map(String.init)
            let rootName = URL(fileURLWithPath: root).lastPathComponent
            guard let src = parts.firstIndex(of: "src") else { return rootName }
            let module = parts[..<src]
            if module.isEmpty { return rootName }
            return (index == 0 ? Array(module) : [rootName] + module).joined(separator: "/")
        }
        let parts = path.split(separator: "/").map(String.init)
        if let src = parts.lastIndex(of: "src"), src > 0 { return parts[src - 1] }
        return URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
    }

    /// Short chip label for one definition: the last two module folders plus a
    /// non-default qualifier, e.g. `chat/impl`, `chat/impl · night`, `theme · Kotlin`.
    public static func definitionLabel(module: String, qualifier: String) -> String {
        let short = module.split(separator: "/").suffix(2).joined(separator: "/")
        let suffix: String
        switch qualifier {
        case "values", "": suffix = ""
        case "Kotlin": suffix = "Kotlin"
        default: suffix = qualifier.hasPrefix("values-") ? String(qualifier.dropFirst("values-".count)) : qualifier
        }
        return suffix.isEmpty ? short : short + " · " + suffix
    }

    /// Search producing the input of `parseColorResources`.
    public static let colorIndexTerm = SearchTerm(kind: .text, label: "colors",
        patterns: [#"<color\s+name="#, #"Color\(\s*0x[0-9A-Fa-f]{8}"#], globs: ["*.xml", "*.kt"], fixedString: false)
    /// `#RGB`, `#ARGB`, `#RRGGBB`, `#AARRGGBB` -> ARGB.
    public static func parseHexColor(_ text: String) -> UInt32? {
        var hex = text.trimmingCharacters(in: .whitespaces)
        guard hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let value = UInt32(hex, radix: 16) else { return nil }
        return hex.count == 6 ? 0xFF00_0000 | value : value
    }

    private static let xmlColor = try! NSRegularExpression(pattern: #"<color\s+name="([^"]+)"[^>]*>\s*([^<\s]+)\s*</color>"#)
    private static let composeColor = try! NSRegularExpression(pattern: #"\b(?:val|var)\s+(\w+)\s*(?::\s*Color\s*)?=\s*Color\(\s*0x([0-9A-Fa-f]{8})\s*\)"#)

    /// Parses `path:line:text` lines from searching `<color name=` in XML and
    /// `Color(0x…)` in Kotlin, resolving `@color/` references (same folder first,
    /// then `values`).
    public static func parseColorResources(_ output: String) -> [ColorResource] {
        parseColorResources(matches: parseMatches(output, limit: .max))
    }

    public static func parseColorResources(matches: [SourceMatch], isCancelled: () -> Bool = { false }) -> [ColorResource] {
        struct Raw { let name, value, path, qualifier: String; let line: Int; let compose: Bool }
        var raws: [Raw] = []
        for match in matches {
            if isCancelled() { return [] }
            let ns = match.preview as NSString
            let range = NSRange(location: 0, length: ns.length)
            if match.path.hasSuffix(".xml") {
                let folder = URL(fileURLWithPath: match.path).deletingLastPathComponent().lastPathComponent
                for m in xmlColor.matches(in: match.preview, range: range) {
                    raws.append(Raw(name: ns.substring(with: m.range(at: 1)), value: ns.substring(with: m.range(at: 2)),
                                    path: match.path, qualifier: folder, line: match.line, compose: false))
                }
            } else {
                for m in composeColor.matches(in: match.preview, range: range) {
                    raws.append(Raw(name: ns.substring(with: m.range(at: 1)), value: "#" + ns.substring(with: m.range(at: 2)),
                                    path: match.path, qualifier: "Kotlin", line: match.line, compose: true))
                }
            }
        }
        var byQualifier: [String: [String: String]] = [:]
        for raw in raws where !raw.compose { byQualifier[raw.qualifier, default: [:]][raw.name] = raw.value }
        func resolve(_ value: String, qualifier: String, depth: Int = 0) -> UInt32? {
            if let direct = parseHexColor(value) { return direct }
            guard depth < 8, value.hasPrefix("@color/") else { return nil }
            let name = String(value.dropFirst("@color/".count))
            guard let next = byQualifier[qualifier]?[name] ?? byQualifier["values"]?[name] else { return nil }
            return resolve(next, qualifier: qualifier, depth: depth + 1)
        }
        return raws.map {
            ColorResource(name: $0.name, argb: resolve($0.value, qualifier: $0.qualifier), rawValue: $0.value,
                          path: $0.path, line: $0.line, qualifier: $0.qualifier)
        }
    }

    /// Opaque resources within `tolerance` per channel of the picked color, closest first.
    /// Translucent resources are skipped: a screenshot pixel is already blended.
    public static func matchColor(red: Int, green: Int, blue: Int, in resources: [ColorResource],
                                  tolerance: Int = 4, limit: Int = 10) -> [ColorMatch] {
        let matches = resources.compactMap { resource -> ColorMatch? in
            guard let argb = resource.argb, argb >> 24 == 0xFF else { return nil }
            let d = max(abs(Int((argb >> 16) & 0xFF) - red), abs(Int((argb >> 8) & 0xFF) - green), abs(Int(argb & 0xFF) - blue))
            return d <= tolerance ? ColorMatch(resource: resource, distance: d) : nil
        }
        return Array(matches.sorted {
            ($0.distance, $0.resource.qualifier, $0.resource.name) < ($1.distance, $1.resource.qualifier, $1.resource.name)
        }.prefix(limit))
    }
    // MARK: Source search terms

    public enum SearchKind: String, Sendable {
        case activity = "Activity", fragment = "Fragment", viewID = "View ID", text = "Text"

        /// Accepts the raw values written before the UI was localized ("文字" for `.text`).
        public init?(stored raw: String) {
            if raw == "文字" { self = .text } else { self.init(rawValue: raw) } // l10n-ignore
        }

        public var label: String {
            switch self {
            case .activity: return "Activity"
            case .fragment: return "Fragment"
            case .viewID: return "View ID"
            case .text: return L("Text")
            }
        }

        /// Display label for a kind stored as a string (e.g. `DesignReview.SourceHit.kind`); unknown values pass through.
        public static func label(forStored raw: String) -> String { SearchKind(stored: raw)?.label ?? raw }
    }

    public struct SearchTerm: Equatable, Sendable {
        public let kind: SearchKind
        public let label: String
        /// Extended regular expressions (ripgrep / grep -E compatible).
        public let patterns: [String]
        /// File globs such as `*.kt`.
        public let globs: [String]
        public let fixedString: Bool
    }

    static func escapeRegex(_ text: String) -> String {
        NSRegularExpression.escapedPattern(for: text)
    }

    /// `tv_user_name` -> `tvUserName`, the ViewBinding / Kotlin synthetic property name.
    public static func camelCase(_ snake: String) -> String {
        let parts = snake.split(separator: "_")
        guard parts.count > 1 else { return snake }
        return parts.enumerated().map { $0 == 0 ? String($1) : $1.prefix(1).uppercased() + $1.dropFirst() }.joined()
    }

    public static func searchTerms(activity: ActivityName?, fragments: [String], node: Node?, appPackage: String?) -> [SearchTerm] {
        let code = ["*.kt", "*.java"]
        var terms: [SearchTerm] = []
        if let activity {
            terms.append(SearchTerm(kind: .activity, label: activity.simpleName,
                patterns: ["(class|object) +\(escapeRegex(activity.simpleName))\\b"], globs: code, fixedString: false))
        }
        for fragment in fragments {
            let name = fragment.split(separator: ".").last.map(String.init) ?? fragment
            terms.append(SearchTerm(kind: .fragment, label: name,
                patterns: ["(class|object) +\(escapeRegex(name))\\b"], globs: code, fixedString: false))
        }
        if let node {
            let owner = node.resourceID.split(separator: ":").first.map(String.init) ?? ""
            // System ids such as android:id/content are not in the project.
            if !node.idName.isEmpty && owner != "android" && (appPackage == nil || owner == appPackage || owner.isEmpty || owner == "app") {
                let name = escapeRegex(node.idName)
                var patterns = ["@\\+?id/\(name)\"", "R\\.id\\.\(name)\\b"]
                let camel = camelCase(node.idName)
                if camel != node.idName { patterns.append("\\.\(escapeRegex(camel))\\b") }
                terms.append(SearchTerm(kind: .viewID, label: node.idName, patterns: patterns,
                                        globs: ["*.xml"] + code, fixedString: false))
            }
            let text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && text.count <= 80 && !text.contains("\n") {
                terms.append(SearchTerm(kind: .text, label: text, patterns: [text],
                                        globs: ["*.xml", "*.kt", "*.java"], fixedString: true))
            }
        }
        return terms
    }

    public struct SourceMatch: Hashable, Sendable {
        public let path: String
        public let line: Int
        public let preview: String
        public init(path: String, line: Int, preview: String) {
            self.path = path; self.line = line; self.preview = preview
        }
    }

    /// Parses `path:line:text` lines printed by `rg -n` or `grep -rn`.
    public static func parseMatches(_ output: String, limit: Int) -> [SourceMatch] {
        var result: [SourceMatch] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let parts = raw.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let line = Int(parts[1]) else { continue }
            result.append(SourceMatch(path: String(parts[0]), line: line,
                                      preview: parts[2].trimmingCharacters(in: .whitespaces)))
            if result.count >= limit { break }
        }
        return result
    }
}
