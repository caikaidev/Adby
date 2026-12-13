#if os(macOS)
import AppKit
import Foundation

/// A deterministic dump of the app's own semantic tree, so UI tests and headless
/// automation can address a control by identifier and role instead of by
/// coordinates or a localized title.
///
/// The tree comes from `SemanticRegistry` (declared by the views), not from the
/// AppKit accessibility bridge: that bridge stays empty until an AX client
/// attaches, which never happens in tests or headless runs.
enum AppSemanticTree {
    struct Element: Equatable {
        var scope: String
        var identifier: String
        var role: SemanticRole
        var label: String
        var enabled: Bool?
        /// Global screen coordinates in points.
        var frame: CGRect
    }

    struct Window: Equatable {
        /// The registry scope, e.g. `main` or a window-specific scope.
        var title: String
        var elements: [Element]
    }

    @MainActor
    static func capture(scope: String? = nil) -> [Window] {
        var order: [String] = []
        var grouped: [String: [Element]] = [:]
        for entry in SemanticRegistry.shared.entries(scope: scope) {
            if grouped[entry.scope] == nil { order.append(entry.scope) }
            grouped[entry.scope, default: []].append(Element(scope: entry.scope, identifier: entry.identifier,
                                                            role: entry.role, label: entry.label,
                                                            enabled: entry.enabled, frame: entry.frame))
        }
        return order.map { Window(title: $0, elements: grouped[$0] ?? []) }
    }

    @MainActor
    static func element(identifier: String, scope: String? = nil) -> Element? {
        capture(scope: scope).lazy.flatMap(\.elements).first { $0.identifier == identifier }
    }

    @MainActor
    static func identifiers(scope: String? = nil) -> [String] {
        capture(scope: scope).flatMap(\.elements).map(\.identifier)
    }
}
#endif
