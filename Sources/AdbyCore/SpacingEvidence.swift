import Foundation

extension PageInspection {
    /// Runtime properties are evidence, not a decomposition of screen-space gaps.
    /// Even equal values do not prove causality (constraints, scrolling, transforms).
    public struct SpacingEvidence {
        public let node: Node
        public let parentOffsets: Insets?
        public var margin: Insets? { node.margins }
        public var padding: Insets? { node.padding }
        public var parentPadding: Insets? { node.parent?.padding }

        public init(node: Node) {
            self.node = node
            if let b = node.bounds, let p = node.parent?.bounds {
                parentOffsets = Insets(left: b.x - p.x, top: b.y - p.y,
                                       right: p.maxX - b.maxX, bottom: p.maxY - b.maxY)
            } else {
                parentOffsets = nil
            }
        }

        public static var explanation: String {
            L("Spacing source is not determined. Runtime properties below are references, not a decomposition of the measured distance. Constraints, alignment, scrolling and transforms can also affect it.")
        }

        public static var unavailableExplanation: String {
            L("Spacing source unknown: this node has no readable margin or padding. Accessibility bounds do not expose these properties. Compose has no layout_margin; spacing may come from padding, Spacer, spacedBy or contentPadding. View host properties do not describe Compose modifiers.")
        }
    }
}
