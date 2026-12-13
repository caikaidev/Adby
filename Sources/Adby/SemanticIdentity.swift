#if os(macOS)
/// Stable identifiers for the controls automation and UI tests act on. The same
/// string feeds `accessibilityIdentifier`, the host tree dump, and the keyboard
/// shortcut ids where they overlap, so a control can be addressed without
/// coordinates or a localized title.
///
/// Rules: lowercase dot-namespaced, one owner per identifier, never localized,
/// never derived from a label. Adding an identifier is a compatibility promise
/// to `docs/automation.md`; renaming one is a breaking change.
enum ControlID {
    // Window chrome
    static let changesToggle = "toolbar.changes"
    static let logcatToggle = "toolbar.logcat"
    static let mirrorToggle = "toolbar.mirror"
    static let importImage = "toolbar.importImage"
    static let workspaceLayout = "toolbar.workspaceLayout"
    static let refreshDevices = "toolbar.refreshDevices"
    static let sourceSearch = "toolbar.sourceSearch"
    static let inspect = "toolbar.inspect"
    static let agent = "toolbar.agent"

    // Logcat
    static let logcatStart = "logcat.start"
    static let logcatStop = "logcat.stop"
    static let logcatRestart = "logcat.restart"
    static let logcatRefreshPackages = "logcat.refreshPackages"
    static let logcatFollow = "logcat.follow"
    static let logcatFreeze = "logcat.freeze"
    static let logcatClear = "logcat.clear"
    static let logcatCopy = "logcat.copy"

    /// Every identifier declared above, for uniqueness checks and docs.
    static let all: [String] = [
        changesToggle, logcatToggle, mirrorToggle, importImage, workspaceLayout,
        refreshDevices, sourceSearch, inspect, agent,
        logcatStart, logcatStop, logcatRestart, logcatRefreshPackages,
        logcatFollow, logcatFreeze, logcatClear, logcatCopy,
    ]
}
#endif
