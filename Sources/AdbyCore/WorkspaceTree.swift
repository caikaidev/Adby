import Foundation

/// Process ownership belongs to the session store. A leaf is only a reference.
public enum WorkspaceLeaf: Equatable, Hashable, Sendable {
    case shell(UUID), agent, history, verification, source, empty
}

public indirect enum WorkspaceTree: Equatable, Sendable {
    case leaf(WorkspaceLeaf)
    case split(stacked: Bool, WorkspaceTree, WorkspaceTree)

    public var leaves: [WorkspaceLeaf] {
        switch self {
        case .leaf(let item): return [item]
        case .split(_, let left, let right): return left.leaves + right.leaves
        }
    }

    public func replacing(_ item: WorkspaceLeaf, with next: WorkspaceTree?) -> WorkspaceTree? {
        switch self {
        case .leaf(let current): return current == item ? next : self
        case .split(let vertical, let first, let second):
            let a = first.replacing(item, with: next)
            let b = second.replacing(item, with: next)
            guard let a, let b else { return a ?? b }
            return .split(stacked: vertical, a, b)
        }
    }
}

public struct WorkspaceArrangement: Equatable, Sendable {
    public private(set) var tree: WorkspaceTree
    public private(set) var focus: WorkspaceLeaf
    public var zoomed = false

    public init(_ initial: WorkspaceLeaf) {
        tree = .leaf(initial)
        focus = initial
    }

    public mutating func show(_ leaf: WorkspaceLeaf, splitStacked: Bool? = nil) {
        if !tree.leaves.contains(leaf) {
            let replacement: WorkspaceTree
            if let splitStacked, focus != .empty {
                replacement = .split(stacked: splitStacked, .leaf(focus), .leaf(leaf))
            } else {
                replacement = .leaf(leaf)
            }
            tree = tree.replacing(focus, with: replacement) ?? replacement
        }
        if splitStacked != nil { zoomed = false }
        focus = leaf
    }

    public mutating func hide(_ leaf: WorkspaceLeaf, fallback: WorkspaceLeaf) {
        guard let remaining = tree.replacing(leaf, with: nil) else {
            self = WorkspaceArrangement(fallback)
            return
        }
        tree = remaining
        if focus == leaf { focus = remaining.leaves[0] }
        zoomed = false
    }
}

public enum WorkspaceNaming {
    public static func slug(_ title: String) -> String {
        let parts = title.lowercased().split { !$0.isLetter && !$0.isNumber }
        return String(parts.joined(separator: "-").prefix(56))
    }
}
