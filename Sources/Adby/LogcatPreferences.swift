#if os(macOS)
import Foundation

enum LogcatPreferences {
    static let fontSizeKey = "adby.logcatFontSize"
    static let defaultFontSize = 12.0
    static let fontSizeRange = 9.0...28.0

    static func normalizedFontSize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFontSize }
        return min(fontSizeRange.upperBound, max(fontSizeRange.lowerBound, value))
    }
}
#endif
