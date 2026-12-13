#if os(macOS)
import AppKit
import SwiftUI

/// Named motion tokens. Panels should not hard-code their own durations: one
/// token keeps hover, disclosure and copy-confirmation feedback consistent, and
/// reduce motion turns every token into an instant state change.
enum AdbyMotion: String, CaseIterable {
    /// Hover, selection and small color changes.
    case instant
    /// Disclosure, toolbar toggles and panel transitions.
    case snappy
    /// Content replacement where the eye should follow the change.
    case gentle
    /// Sheet and overlay entrance; the slowest token.
    case overlay

    var duration: Double {
        switch self {
        case .instant: return 0.12
        case .snappy: return 0.15
        case .gentle: return 0.2
        case .overlay: return 0.3
        }
    }

    /// Pure form used by tests and by callers that already know the setting.
    func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: duration)
    }

    @MainActor
    var animation: Animation? {
        animation(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}

/// `withAnimation` that respects the system Reduce Motion setting.
@MainActor
func withAdbyMotion<Result>(_ motion: AdbyMotion, _ body: () -> Result) -> Result {
    guard let animation = motion.animation else { return body() }
    return withAnimation(animation, body)
}
#endif
