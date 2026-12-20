#if os(macOS)
import AppKit
import SwiftUI

/// The role a control plays, in the vocabulary automation reasons about. Keep it
/// small: an over-specific role is worse than a label.
enum SemanticRole: String, CaseIterable, Sendable {
    case button, toggle, menu, field, list, container, text, custom
}

/// An explicit registry of the controls the app renders.
///
/// The AppKit accessibility bridge only materializes its tree when an AX client
/// (VoiceOver, XCUITest) is attached, so it is empty during unit tests and
/// headless runs. Registering from the view modifier keeps the tree available
/// in-process and deterministic, and the modifier still sets the accessibility
/// identifier for real clients.
@MainActor
final class SemanticRegistry {
    struct Entry: Equatable {
        var scope: String
        var identifier: String
        var role: SemanticRole
        var label: String
        var enabled: Bool?
        /// Global screen coordinates in points.
        var frame: CGRect
    }

    static let shared = SemanticRegistry()
    private var entries: [String: Entry] = [:]

    private func key(scope: String, identifier: String) -> String { scope + "|" + identifier }

    func register(scope: String, identifier: String, role: SemanticRole, label: String,
                  enabled: Bool?, frame: CGRect) {
        entries[key(scope: scope, identifier: identifier)] = Entry(scope: scope, identifier: identifier,
                                                                  role: role, label: label, enabled: enabled,
                                                                  frame: frame)
    }

    func unregister(scope: String, identifier: String) {
        entries.removeValue(forKey: key(scope: scope, identifier: identifier))
    }

    /// Deterministic and layout-ordered: top to bottom, then left to right.
    /// Controls that have not been laid out yet fall back to their identifier.
    func entries(scope: String? = nil) -> [Entry] {
        entries.values
            .filter { scope == nil || $0.scope == scope }
            .sorted {
                if $0.frame.minY != $1.frame.minY { return $0.frame.minY < $1.frame.minY }
                if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
                return $0.identifier < $1.identifier
            }
    }

    func reset(scope: String? = nil) {
        if let scope {
            entries = entries.filter { $0.value.scope != scope }
        } else {
            entries.removeAll()
        }
    }
}

private struct SemanticControlModifier: ViewModifier {
    let identifier: String
    let role: SemanticRole
    let label: String
    let enabled: Bool?
    let scope: String

    func body(content: Content) -> some View {
        content
            .accessibilityIdentifier(identifier)
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { update(proxy) }
                    .onChange(of: proxy.size) { _, _ in update(proxy) }
            })
            .onDisappear { SemanticRegistry.shared.unregister(scope: scope, identifier: identifier) }
    }

    private func update(_ proxy: GeometryProxy) {
        SemanticRegistry.shared.register(scope: scope, identifier: identifier, role: role, label: label,
                                         enabled: enabled, frame: proxy.frame(in: .global))
    }
}

extension View {
    /// Registers this control with `SemanticRegistry` and sets its accessibility
    /// identifier. A nil or empty identifier is a no-op, so callers can pass an
    /// optional id without branching.
    @ViewBuilder
    func semanticControl(_ identifier: String?, role: SemanticRole, label: String,
                         enabled: Bool? = nil, scope: String = "main") -> some View {
        if let identifier, !identifier.isEmpty {
            modifier(SemanticControlModifier(identifier: identifier, role: role, label: label,
                                             enabled: enabled, scope: scope))
        } else {
            self
        }
    }
}
#endif
