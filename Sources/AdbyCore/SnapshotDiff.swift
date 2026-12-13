import Foundation

/// Compares two captures of the same page and reports what a reviewer would see
/// changed. Uses `SnapshotOracle` keys, so identity survives reordering.
///
/// Deliberately reports geometry and text, not causes: a moved button and a
/// margin change both end up as a moved rectangle. Purely visual noise (a clock
/// label, a counter) must be ignored by key prefix; there is no heuristic that
/// can tell those apart from content.
public enum SnapshotDiff {
    public struct Options: Sendable, Equatable {
        /// Ignore rectangles whose origin moved at most this many px.
        public var movementThresholdPx: Int
        /// Ignore rectangles whose size changed at most this many px.
        public var sizeThresholdPx: Int
        public var includeHidden: Bool
        public var compareText: Bool
        public var compareState: Bool
        /// Keys with these prefixes are never compared (e.g. `text:` for a clock).
        public var ignoredKeyPrefixes: [String]

        public init(movementThresholdPx: Int = 2, sizeThresholdPx: Int = 2,
                    includeHidden: Bool = false, compareText: Bool = true, compareState: Bool = true,
                    ignoredKeyPrefixes: [String] = []) {
            self.movementThresholdPx = movementThresholdPx; self.sizeThresholdPx = sizeThresholdPx
            self.includeHidden = includeHidden; self.compareText = compareText; self.compareState = compareState
            self.ignoredKeyPrefixes = ignoredKeyPrefixes
        }
    }

    public enum Kind: String, Sendable, Equatable {
        case added, removed, moved, resized, textChanged, visibilityChanged
    }

    public struct Change: Sendable, Equatable {
        public var kind: Kind
        /// Stable key from `SnapshotOracle`, scoped to one window.
        public var key: String
        public var window: String
        public var className: String
        public var pathBefore: String?
        public var pathAfter: String?
        public var boundsBefore: PageInspection.Rect?
        public var boundsAfter: PageInspection.Rect?
        /// Human-readable delta, already clipped; never used for matching.
        public var detail: String?
    }

    public struct Result: Sendable, Equatable {
        public var changes: [Change]
        public var isIdentical: Bool { changes.isEmpty }
        public var added: Int { changes.filter { $0.kind == .added }.count }
        public var removed: Int { changes.filter { $0.kind == .removed }.count }
        public var moved: Int { changes.filter { $0.kind == .moved }.count }
        public var resized: Int { changes.filter { $0.kind == .resized }.count }
        public var textChanged: Int { changes.filter { $0.kind == .textChanged }.count }
        public var visibilityChanged: Int { changes.filter { $0.kind == .visibilityChanged }.count }

        public var summary: String {
            guard !changes.isEmpty else { return L("No changes since the previous capture") }
            var parts: [String] = []
            if added > 0 { parts.append(L("%@ added", added)) }
            if removed > 0 { parts.append(L("%@ removed", removed)) }
            if moved > 0 { parts.append(L("%@ moved", moved)) }
            if resized > 0 { parts.append(L("%@ resized", resized)) }
            if textChanged > 0 { parts.append(L("%@ text", textChanged)) }
            if visibilityChanged > 0 { parts.append(L("%@ visibility", visibilityChanged)) }
            return parts.joined(separator: " · ")
        }
    }

    public static func compare(_ before: PageInspection.Snapshot, _ after: PageInspection.Snapshot,
                               options: Options = Options()) -> Result {
        let beforeWindow = SnapshotOracle.document(before).windows
        let afterWindow = SnapshotOracle.document(after).windows
        let beforeEntries = entries(beforeWindow, options: options)
        let afterEntries = entries(afterWindow, options: options)
        var beforeIndex: [String: Entry] = [:]
        for entry in beforeEntries { beforeIndex[entry.id] = entry }
        var afterIndex: [String: Entry] = [:]
        for entry in afterEntries { afterIndex[entry.id] = entry }

        var changes: [Change] = []
        for entry in afterEntries {
            let previous = beforeIndex[entry.id]?.node
            guard let previous else {
                changes.append(Change(kind: .added, key: entry.node.key, window: entry.window,
                                      className: entry.node.className, pathBefore: nil, pathAfter: entry.node.path,
                                      boundsBefore: nil, boundsAfter: entry.node.bounds, detail: nil))
                continue
            }
            changes.append(contentsOf: modifications(previous, entry.node, window: entry.window, options: options))
        }
        for entry in beforeEntries where afterIndex[entry.id] == nil {
            changes.append(Change(kind: .removed, key: entry.node.key, window: entry.window,
                                  className: entry.node.className, pathBefore: entry.node.path, pathAfter: nil,
                                  boundsBefore: entry.node.bounds, boundsAfter: nil, detail: nil))
        }
        return Result(changes: changes)
    }

    private static func modifications(_ before: SnapshotOracle.Node, _ after: SnapshotOracle.Node,
                                      window: String, options: Options) -> [Change] {
        var changes: [Change] = []
        func make(_ kind: Kind, _ detail: String? = nil) -> Change {
            Change(kind: kind, key: after.key, window: window, className: after.className,
                   pathBefore: before.path, pathAfter: after.path,
                   boundsBefore: before.bounds, boundsAfter: after.bounds, detail: detail)
        }
        if let b = before.bounds, let a = after.bounds {
            if abs(b.width - a.width) > options.sizeThresholdPx || abs(b.height - a.height) > options.sizeThresholdPx {
                changes.append(make(.resized, "\(b.width)×\(b.height) → \(a.width)×\(a.height) px"))
            }
            if abs(b.x - a.x) > options.movementThresholdPx || abs(b.y - a.y) > options.movementThresholdPx {
                changes.append(make(.moved, "(\(b.x),\(b.y)) → (\(a.x),\(a.y)) px"))
            }
        } else if (before.bounds == nil) != (after.bounds == nil) {
            changes.append(make(.resized, after.bounds == nil
                                ? L("Bounds are no longer reported")
                                : L("Bounds are now reported")))
        }
        if options.compareState, before.visible != after.visible || before.hidden != after.hidden {
            changes.append(make(.visibilityChanged, after.visible ? L("Now visible") : L("Now hidden")))
        }
        if options.compareText, before.text != after.text {
            changes.append(make(.textChanged, "\"\(clip(before.text))\" → \"\(clip(after.text))\""))
        }
        return changes
    }

    private struct Entry {
        let id: String
        let window: String
        let node: SnapshotOracle.Node
    }

    /// Window identity comes from type and title, with an occurrence suffix so two
    /// dialogs with the same title do not overwrite each other.
    private static func entries(_ windows: [SnapshotOracle.Window], options: Options) -> [Entry] {
        var occurrences: [String: Int] = [:]
        var entries: [Entry] = []
        for window in windows {
            let base = "\(window.type)|\(window.title.isEmpty ? "#\(window.index)" : window.title)"
            let seen = (occurrences[base] ?? 0) + 1
            occurrences[base] = seen
            let id = seen == 1 ? base : "\(base)#\(seen)"
            for node in window.nodes where options.includeHidden || node.visible {
                guard !options.ignoredKeyPrefixes.contains(where: { node.key.hasPrefix($0) }) else { continue }
                entries.append(Entry(id: "\(id)|\(node.key)", window: id, node: node))
            }
        }
        return entries
    }

    private static func clip(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count <= 32 ? flat : String(flat.prefix(32)) + "…"
    }
}
