#if os(macOS)
import SwiftUI

/// Liquid Glass cards on macOS 26; older systems keep flat panel colors.
/// Window bars use safeAreaBar without background extension to avoid text
/// ghosting. Toolbar buttons stay plain text/icons, not glass capsules.
/// Requires the macOS 26 SDK to build; runtime checks keep deployment at macOS 14.
extension View {
    /// Background of a full-width bar placed in a `safeAreaBar`: nothing on
    /// macOS 26 (the bar is glass already), the panel color before that.
    @ViewBuilder func chromeBackground() -> some View {
        if #available(macOS 26.0, *) {
            self
        } else {
            self.background(Theme.panel)
        }
    }

    /// Card on the canvas: glass on macOS 26, surface + hairline before. The
    /// glass shape gets a slightly larger radius to match macOS 26 metrics.
    @ViewBuilder func glassCard(cornerRadius: CGFloat = 8) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius + 4))
        } else {
            self
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(Theme.separator))
        }
    }

    /// Floating overlay (toast): glass on macOS 26, panel + shadow before.
    @ViewBuilder func floatingChrome(cornerRadius: CGFloat = 14) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            self
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: cornerRadius - 6))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius - 6).stroke(Theme.separator))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        }
    }
}
#endif
