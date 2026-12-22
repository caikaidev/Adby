#if os(macOS)
import SwiftUI
import AdbyCore

enum LogcatDock: String, CaseIterable {
    case left, right, bottom
    var title: String {
        switch self {
        case .left: return L("Left")
        case .right: return L("Right")
        case .bottom: return L("Bottom")
        }
    }
}

/// The content area is always one of three explicit layouts. Split keeps both
/// panes mounted; a narrow window temporarily shows the last exclusive view so
/// a running TUI is never rebuilt.
enum WorkspaceViewMode: String, CaseIterable, Identifiable {
    case terminal, changes, split
    var id: String { rawValue }
    var title: String {
        switch self {
        case .terminal: return L("Terminal")
        case .changes: return L("Changes")
        case .split: return L("Split")
        }
    }
}

/// Layout choices belong to a project, not the whole app: switching between
/// repositories restores that project's last view, split ratio and file list.
@MainActor
final class WorkspacePreferences: ObservableObject {
    nonisolated static let defaultSplitRatio = 0.5
    nonisolated static let splitRatioRange = 0.3...0.7

    @Published var mode: WorkspaceViewMode = .terminal {
        didSet {
            guard !loading else { return }
            if mode != .split, lastExclusive != mode { lastExclusive = mode }
            persist()
        }
    }
    @Published var lastExclusive: WorkspaceViewMode = .terminal {
        didSet { guard !loading else { return }; persist() }
    }
    @Published var splitRatio: Double = defaultSplitRatio {
        didSet { guard !loading else { return }; persist() }
    }
    @Published var changesListWidth: Double = WorkspaceFrames.defaultChangesListWidth {
        didSet { guard !loading else { return }; persist() }
    }
    /// Split was requested but the panes are too narrow, so only `lastExclusive`
    /// is on screen. Reported by the pane layout; never persisted.
    @Published var splitFallbackActive = false

    private var projectKey = "default"
    private var loading = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load(projectPath: String) {
        let key = Self.key(for: projectPath)
        guard key != projectKey || !loaded else { return }
        loading = true
        projectKey = key
        loaded = true
        let prefix = "adby.layout.\(key)."
        if let raw = defaults.string(forKey: prefix + "mode"),
           let stored = WorkspaceViewMode(rawValue: raw) {
            // An older build could save the exclusive Changes page; it is now
            // the side-by-side review, so normalize instead of opening full screen.
            mode = stored == .changes ? .split : stored
        } else {
            // Migrate the old global Changes sidebar toggle once.
            mode = defaults.bool(forKey: "adby.layout.changesVisible") ? .split : .terminal
        }
        lastExclusive = WorkspaceViewMode(rawValue: defaults.string(forKey: prefix + "lastExclusive") ?? "")
            ?? (mode == .split ? .terminal : mode)
        let ratio = defaults.object(forKey: prefix + "splitRatio") as? Double ?? Self.defaultSplitRatio
        splitRatio = ratio.isFinite ? min(max(ratio, Self.splitRatioRange.lowerBound),
                                          Self.splitRatioRange.upperBound) : Self.defaultSplitRatio
        let width = defaults.object(forKey: prefix + "changesListWidth") as? Double
            ?? defaults.object(forKey: "adby.layout.changesSidebarWidth") as? Double
            ?? WorkspaceFrames.defaultChangesListWidth
        changesListWidth = width.isFinite ? min(max(width, WorkspaceFrames.changesListWidthRange.lowerBound),
                                               WorkspaceFrames.changesListWidthRange.upperBound)
            : WorkspaceFrames.defaultChangesListWidth
        loading = false
    }

    /// Changes and the mirror take turns in the right-hand region. Choosing
    /// Changes keeps the terminal and puts the diff beside it; a window too
    /// narrow for split falls back to the exclusive diff (`lastExclusive`).
    /// An exclusive view restored from an older build normalizes on the next click.
    func showChanges() {
        guard mode != .split else { return }
        lastExclusive = .changes
        mode = .split
    }

    private var loaded = false

    private func persist() {
        let prefix = "adby.layout.\(projectKey)."
        defaults.set(mode.rawValue, forKey: prefix + "mode")
        defaults.set(lastExclusive.rawValue, forKey: prefix + "lastExclusive")
        defaults.set(splitRatio, forKey: prefix + "splitRatio")
        defaults.set(changesListWidth, forKey: prefix + "changesListWidth")
    }

    /// Short, stable key: paths are long and must not be used raw in UserDefaults keys.
    static func key(for path: String) -> String {
        guard !path.isEmpty else { return "default" }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

/// Pure geometry keeps pane identity stable while docking/hiding. The terminal
/// controller and Logcat's query, selection and frozen snapshot are not recreated.
struct WorkspaceFrames {
    static let defaultChangesListWidth = 240.0
    static let changesListWidthRange = 180.0...320.0
    static let minimumDiffWidth = 360.0
    static let splitDividerWidth = 8.0
    static let minimumSplitPaneWidth = 480.0
    static let minimumSplitContentWidth = 1120.0
    static let compactChangesWidth = 760.0

    static let mirrorWidthKey = "adby.layout.mirrorWidth"
    static let inspectorWidthKey = "adby.layout.inspectorWidth"
    static let defaultMirrorWidth = 380.0
    static let mirrorWidthRange = 220.0...900.0
    static let defaultInspectorWidth = 440.0
    static let inspectorWidthRange = 320.0...1_000.0
    static let inspectorSplitWidth = 7.0

    var requestedMode: WorkspaceViewMode
    /// What is actually shown: a narrow window falls back from split.
    let mode: WorkspaceViewMode
    let splitUnavailable: Bool
    let showsChangesFileList: Bool

    var terminal: CGRect
    var changes: CGRect = .zero
    var splitDivider: CGRect = .zero
    var logcat: CGRect = .zero
    var logDivider: CGRect = .zero
    /// The whole mirror column, always at the right edge.
    var mirror: CGRect = .zero
    var mirrorDivider: CGRect = .zero
    /// Inside `mirror`: the device screen, then (inspect mode only) the split and inspector details.
    var mirrorScreen: CGRect = .zero
    var inspectorSplit: CGRect = .zero
    var inspector: CGRect = .zero

    init(size: CGSize, mode: WorkspaceViewMode, fallbackMode: WorkspaceViewMode,
         showLogcat: Bool, dock: LogcatDock, logFraction: Double,
         splitRatio: Double = WorkspacePreferences.defaultSplitRatio,
         showMirror: Bool = false, inspecting: Bool = false,
         mirrorWidth: Double = defaultMirrorWidth, inspectorWidth: Double = defaultInspectorWidth) {
        self.requestedMode = mode
        var main = CGRect(origin: .zero, size: size)
        if showMirror {
            // Keep room for whichever arrangement the request needs; the actual
            // fallback below may need less, never more.
            let leftReserve = 360.0 + (requestedMode == .split ? 440 : (requestedMode == .changes ? 280 : 0))
                + (showLogcat && dock != .bottom ? 246 : 0)
            let fit = Self.fitMirror(available: max(0, size.width - 6), preferred: max(0, size.width - 6 - leftReserve),
                                     inspecting: inspecting, screen: mirrorWidth, inspector: inspectorWidth)
            let total = fit.screen + fit.split + fit.inspector
            let x = size.width - total
            mirror = CGRect(x: x, y: 0, width: total, height: size.height)
            mirrorDivider = CGRect(x: x - 6, y: 0, width: 6, height: size.height)
            mirrorScreen = CGRect(x: x, y: 0, width: fit.screen, height: size.height)
            if inspecting {
                inspectorSplit = CGRect(x: mirrorScreen.maxX, y: 0, width: fit.split, height: size.height)
                inspector = CGRect(x: inspectorSplit.maxX, y: 0, width: fit.inspector, height: size.height)
            }
            main.size.width = max(0, x - 6)
        }
        if showLogcat {
            let fraction = min(max(logFraction.isFinite ? logFraction : 0.32, 0.2), 0.65)
            if dock == .bottom {
                let height = min(max(size.height * fraction, 150), max(0, size.height - 180))
                logcat = CGRect(x: main.minX, y: size.height - height, width: main.width, height: height)
                logDivider = CGRect(x: main.minX, y: logcat.minY - 6, width: main.width, height: 6)
                main.size.height = max(0, logDivider.minY)
            } else {
                let width = min(max(main.width * fraction, requestedMode == .terminal ? 380 : 240),
                                max(0, main.width - (requestedMode == .terminal ? 360 : 280)))
                logcat = CGRect(x: dock == .left ? main.minX : main.maxX - width, y: 0, width: width, height: size.height)
                logDivider = CGRect(x: dock == .left ? logcat.maxX : logcat.minX - 6, y: 0, width: 6, height: size.height)
                if dock == .left { main.origin.x += width + 6 }
                main.size.width = max(0, main.width - width - 6)
            }
        }

        splitUnavailable = requestedMode == .split && main.width < Self.minimumSplitContentWidth
        let effective = splitUnavailable
            ? (fallbackMode == .split ? .terminal : fallbackMode)
            : requestedMode
        self.mode = effective
        showsChangesFileList = effective == .changes &&
            main.width >= Self.compactChangesWidth && main.width >= Self.defaultChangesListWidth + Self.minimumDiffWidth + 6
        switch effective {
        case .terminal:
            terminal = main
        case .changes:
            // Keep the terminal at the full content size while it is hidden.
            // A 1x1 PTY resize would reflow full-screen TUIs on every visit.
            changes = main
            terminal = main
        case .split:
            let usable = max(0, main.width - Self.splitDividerWidth)
            let minPane = min(Self.minimumSplitPaneWidth, usable / 2)
            let requested = usable * (splitRatio.isFinite ? min(max(splitRatio, 0.3), 0.7) : 0.5)
            let terminalWidth = min(max(requested, minPane), max(minPane, usable - minPane))
            terminal = CGRect(x: main.minX, y: main.minY, width: terminalWidth, height: main.height)
            splitDivider = CGRect(x: main.minX + terminalWidth, y: main.minY,
                                  width: Self.splitDividerWidth, height: main.height)
            changes = CGRect(x: splitDivider.maxX, y: main.minY,
                             width: max(0, main.width - terminalWidth - Self.splitDividerWidth),
                             height: main.height)
        }
    }

    /// Requested widths shrink to `preferred` (inspector first, down to its minimum,
    /// then the screen), which keeps the terminal at its reserved width. Only when even
    /// the minimums don't fit does the column take space from the terminal, up to `available`.
    static func fitMirror(available: Double, preferred: Double, inspecting: Bool,
                          screen requestedScreen: Double, inspector requestedInspector: Double)
        -> (screen: Double, split: Double, inspector: Double) {
        func clamp(_ v: Double, _ r: ClosedRange<Double>, _ d: Double) -> Double { min(max(v.isFinite ? v : d, r.lowerBound), r.upperBound) }
        var screen = clamp(requestedScreen, mirrorWidthRange, defaultMirrorWidth)
        var inspector = inspecting ? clamp(requestedInspector, inspectorWidthRange, defaultInspectorWidth) : 0
        let split = inspecting ? inspectorSplitWidth : 0
        func shrink(to limit: Double, screenFloor: Double, inspectorFloor: Double) {
            var excess = screen + split + inspector - limit
            guard excess > 0 else { return }
            let fromInspector = min(excess, max(0, inspector - inspectorFloor))
            inspector -= fromInspector; excess -= fromInspector
            screen -= min(excess, max(0, screen - screenFloor))
        }
        shrink(to: max(preferred, 0), screenFloor: mirrorWidthRange.lowerBound,
               inspectorFloor: inspecting ? inspectorWidthRange.lowerBound : 0)
        shrink(to: available, screenFloor: 0, inspectorFloor: 0)
        if screen + split + inspector > available { return (max(0, available), 0, 0) }
        return (screen, split, inspector)
    }
}

struct WorkspacePanes<Terminal: View, Changes: View, Logs: View, Mirror: View>: View {
    let mode: WorkspaceViewMode
    let fallbackMode: WorkspaceViewMode
    let showLogcat: Bool
    let dock: LogcatDock
    var showMirror = false
    var inspecting = false
    @Binding var splitRatio: Double
    let terminal: Terminal
    let changes: Changes
    let logs: Logs
    /// Receives the frames so the column can lay out its screen and inspector parts.
    let mirror: (WorkspaceFrames) -> Mirror
    var onSplitFallbackChange: (Bool) -> Void = { _ in }
    @AppStorage("adby.layout.logcatBottomFraction") private var bottomFraction = 0.32
    @AppStorage("adby.layout.logcatSideFraction") private var sideFraction = 0.38
    @AppStorage(WorkspaceFrames.mirrorWidthKey) private var mirrorWidth = WorkspaceFrames.defaultMirrorWidth
    @AppStorage(WorkspaceFrames.inspectorWidthKey) private var inspectorWidth = WorkspaceFrames.defaultInspectorWidth
    @State private var logDragStart: Double?
    @State private var splitDragStart: Double?
    @State private var mirrorDragStart: Double?

    var body: some View {
        GeometryReader { geo in
            let fraction = dock == .bottom ? bottomFraction : sideFraction
            let frames = WorkspaceFrames(size: geo.size, mode: mode, fallbackMode: fallbackMode,
                                         showLogcat: showLogcat, dock: dock, logFraction: fraction,
                                         splitRatio: splitRatio, showMirror: showMirror, inspecting: inspecting,
                                         mirrorWidth: mirrorWidth, inspectorWidth: inspectorWidth)
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: 0, height: 0)
                    .onChange(of: frames.splitUnavailable, initial: true) { _, unavailable in
                        onSplitFallbackChange(unavailable)
                    }
                pane(terminal, rect: frames.terminal, visible: frames.mode != .changes)
                pane(changes, rect: frames.changes, visible: frames.mode != .terminal)
                pane(logs, rect: frames.logcat, visible: showLogcat)
                pane(mirror(frames), rect: frames.mirror, visible: showMirror)
                if showLogcat {
                    divider(frames.logDivider)
                        .onTapGesture(count: 2) {
                            if dock == .bottom { bottomFraction = 0.32 } else { sideFraction = 0.38 }
                        }
                        .gesture(DragGesture().onChanged { value in
                            let start = logDragStart ?? fraction
                            logDragStart = start
                            let availableWidth = frames.terminal.width + frames.changes.width + frames.logcat.width + 6
                            let delta = dock == .bottom ? -value.translation.height / max(1, geo.size.height) :
                                value.translation.width / max(1, availableWidth) * (dock == .left ? 1 : -1)
                            let result = min(max(start + delta, 0.2), 0.65)
                            if dock == .bottom { bottomFraction = result } else { sideFraction = result }
                        }.onEnded { _ in logDragStart = nil })
                }
                if frames.mode == .split {
                    divider(frames.splitDivider)
                        .onTapGesture(count: 2) { splitRatio = WorkspacePreferences.defaultSplitRatio }
                        .gesture(DragGesture().onChanged { value in
                            let start = splitDragStart ?? frames.terminal.width
                            splitDragStart = start
                            let usable = max(1, frames.terminal.width + frames.changes.width)
                            let ratio = (start + value.translation.width) / usable
                            splitRatio = min(max(ratio, WorkspacePreferences.splitRatioRange.lowerBound),
                                             WorkspacePreferences.splitRatioRange.upperBound)
                        }.onEnded { _ in splitDragStart = nil })
                }
                if showMirror {
                    divider(frames.mirrorDivider)
                        .onTapGesture(count: 2) { mirrorWidth = WorkspaceFrames.defaultMirrorWidth }
                        .gesture(DragGesture(coordinateSpace: .global).onChanged { value in
                            let start = mirrorDragStart ?? frames.mirrorScreen.width
                            mirrorDragStart = start
                            let range = WorkspaceFrames.mirrorWidthRange
                            mirrorWidth = min(max(start - value.translation.width, range.lowerBound), range.upperBound)
                        }.onEnded { _ in mirrorDragStart = nil })
                }
            }
        }
    }
    private func pane<V: View>(_ view: V, rect: CGRect, visible: Bool) -> some View {
        view.frame(width: max(1, rect.width), height: max(1, rect.height))
            .clipped().opacity(visible ? 1 : 0).allowsHitTesting(visible).disabled(!visible)
            .accessibilityHidden(!visible)
            .offset(x: rect.minX, y: rect.minY)
    }
    private func divider(_ rect: CGRect) -> some View {
        Rectangle().fill(Theme.separator).frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle()).offset(x: rect.minX, y: rect.minY)
            .help(L("Drag to resize; double-click to restore the default"))
    }
}
#endif
