import Foundation

/// A deterministic, byte-stable description of an inspector capture, modelled on
/// the way a native UI framework can dump its element tree for an agent.
///
/// Rules that keep it diffable:
/// - No timestamps, capture ids, `identityHashCode` or raw ViewDebug properties:
///   they change on every run and would make every diff non-empty.
/// - Every node gets a key derived from identity, not position, so a node that
///   keeps its resource id survives a reorder. Duplicate keys get an occurrence
///   suffix (`id:tv_title~2`) in tree order.
/// - Windows and children stay in tree order; the tree order is meaningful.
/// - Encoding sorts keys, so two runs over the same capture produce identical bytes.
public enum SnapshotOracle {
    public static let schemaVersion = 1

    /// Sidecar file name kept next to a captured page screenshot.
    public static func fileName(for pageID: String) -> String { pageID + ".tree.json" }

    public struct Document: Codable, Equatable {
        public var schemaVersion: Int
        public var capture: Capture
        public var windows: [Window]
    }

    public struct Capture: Codable, Equatable {
        public var backend: String
        public var pageKind: String
        public var boundsKind: String
        public var boundsCompleteness: String
        public var captureStability: String
        public var coordinateSpace: PageInspection.CoordinateSpace?
        public var windowCount: Int
        public var nodeCount: Int
        public var visibleNodeCount: Int
    }

    public struct Window: Codable, Equatable {
        public var index: Int
        public var title: String
        public var type: String
        public var layer: Int
        public var nodes: [Node]
    }

    public struct Node: Codable, Equatable {
        public var key: String
        /// Child indexes from the window root, e.g. `0.2.1`.
        public var path: String
        public var depth: Int
        public var className: String
        public var resourceID: String
        public var text: String
        public var contentDescription: String
        public var sourceTag: String
        public var hidden: Bool
        public var visible: Bool
        /// Screen px. Density lives in `capture.coordinateSpace`; do not convert here.
        public var bounds: PageInspection.Rect?
    }

    public static func document(_ snapshot: PageInspection.Snapshot) -> Document {
        var nodeCount = 0
        var visibleCount = 0
        let windows = snapshot.windows.enumerated().map { index, window in
            var occurrences: [String: Int] = [:]
            var nodes: [Node] = []
            func walk(_ node: PageInspection.Node, path: String, depth: Int) {
                let base = baseKey(node, path: path)
                let seen = (occurrences[base] ?? 0) + 1
                occurrences[base] = seen
                let key = seen == 1 ? base : "\(base)~\(seen)"
                let visible = node.isVisible
                nodeCount += 1
                if visible { visibleCount += 1 }
                nodes.append(Node(key: key, path: path, depth: depth, className: node.className,
                                  resourceID: node.resourceID, text: node.text,
                                  contentDescription: node.contentDescription, sourceTag: node.sourceTag,
                                  hidden: node.hidden, visible: visible, bounds: node.bounds))
                for (childIndex, child) in node.children.enumerated() {
                    walk(child, path: "\(path).\(childIndex)", depth: depth + 1)
                }
            }
            for (rootIndex, root) in window.roots.enumerated() {
                walk(root, path: "\(rootIndex)", depth: 0)
            }
            return Window(index: index, title: window.title, type: window.type,
                          layer: window.layer, nodes: nodes)
        }
        return Document(
            schemaVersion: schemaVersion,
            capture: Capture(backend: snapshot.backend,
                             pageKind: snapshot.pageKind.rawValue,
                             boundsKind: snapshot.boundsKind.rawValue,
                             boundsCompleteness: snapshot.boundsCompleteness.rawValue,
                             captureStability: snapshot.captureStability.rawValue,
                             coordinateSpace: snapshot.coordinateSpace,
                             windowCount: windows.count,
                             nodeCount: nodeCount,
                             visibleNodeCount: visibleCount),
            windows: windows)
    }

    /// Deterministic JSON: sorted keys, no timestamp, no platform-dependent order.
    public static func encode(_ snapshot: PageInspection.Snapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        var data = try encoder.encode(document(snapshot))
        data.append(0x0A)
        return data
    }

    public static func json(_ snapshot: PageInspection.Snapshot) throws -> String {
        String(decoding: try encode(snapshot), as: UTF8.self)
    }

    /// Identity first, position last. The path fallback only covers anonymous
    /// container classes, which cannot be told apart any other way.
    static func baseKey(_ node: PageInspection.Node, path: String) -> String {
        if !node.idName.isEmpty { return "id:" + node.idName }
        if !node.sourceTag.isEmpty { return "tag:" + clip(node.sourceTag) }
        if !node.contentDescription.isEmpty { return "cd:" + clip(node.contentDescription) }
        if !node.text.isEmpty { return "text:" + clip(node.text) }
        return "class:" + node.simpleClassName + "@" + path
    }

    private static func clip(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count <= 64 ? flat : String(flat.prefix(64))
    }
}
