#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Inspect mode, embedded in the main window's mirror column like Chrome
/// DevTools device mode: the lossless screenshot replaces the live video on the
/// left, the details sidebar sits to its right. These are the column's parts.
enum InspectorPane {
    static let minCanvasWidth: CGFloat = 220

    /// Width at which a screenshot of `pixelSize` fills `height` in the canvas.
    static func fittedCanvasWidth(pixelSize px: CGSize, height: CGFloat) -> CGFloat {
        let aspect = px.width > 0 && px.height > 0 ? px.width / px.height : 1080.0 / 2340.0
        return (height - 24) * aspect + 24
    }

    struct Toolbar: View {
        @EnvironmentObject private var adby: AdbyModel
        @ObservedObject var inspector: PageInspectorModel

        private func capture() { Task { await adby.captureInspectorPage() } }

        private var canCapture: Bool {
            // A click outside the annotation editor may start saving on mouse-down.
            // Keep the capture button clickable; capture waits for that save.
            !inspector.isCapturing && (!inspector.isReviewBusy || inspector.draft != nil)
                && adby.selectedDeviceReady && inspector.reviewReady
        }

        var body: some View {
            ViewThatFits(in: .horizontal) {
                toolbarContent
                ScrollView(.horizontal) {
                    toolbarContent.fixedSize(horizontal: true, vertical: false)
                }
                .scrollIndicators(.hidden)
                .frame(height: 38)
            }
            .background(Theme.panel)
        }

        private var toolbarContent: some View {
            HStack(spacing: 10) {
                Button(action: capture) {
                    HStack(spacing: 6) {
                        if inspector.isCapturing {
                            ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
                        } else {
                            Image(systemName: "camera.viewfinder")
                        }
                        Text(L("Capture Page"))
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!canCapture)
                .buttonStyle(.borderless)
                .help(L("Take a screenshot and read the current page layout (⌘R); switch to the page on the phone first"))
                Toggle(L("App Windows Only"), isOn: $inspector.applicationOnly)
                    .help(L("Ignore views in system windows such as the status bar and keyboard"))
                Toggle(L("Show All Bounds"), isOn: $inspector.showAllBounds)
                Divider().frame(height: 18)
                Toggle(isOn: Binding(get: { inspector.annotating }, set: { if $0 != inspector.annotating { inspector.toggleAnnotating() } })) {
                    Label(inspector.review.annotationCount > 0 ? L("Annotate (%@)", inspector.review.annotationCount) : L("Annotate"), systemImage: "text.bubble")
                }
                .toggleStyle(.button)
                .disabled(inspector.screenshot == nil || inspector.isCapturing || inspector.isReviewBusy || !inspector.reviewReady)
                .help(L("Annotation mode (A): click a view to annotate it, or drag to select a region without views. Outside annotation mode, right-click a view to annotate it directly"))
                InspectorAnnotationRefreshButton(isAnnotating: inspector.annotating, canCapture: canCapture, action: capture)
                Spacer(minLength: 4)
                Button { Task { await adby.exitInspectMode() } } label: {
                    Label(L("Exit Inspect"), systemImage: "xmark.circle").lineLimit(1)
                }
                .buttonStyle(.borderless)
                .help(L("Save the open annotation and return to the live mirror (Esc)"))
            }
            .toggleStyle(.checkbox)
            .font(AppFont.callout)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 38)
        }
    }

    struct StatusBar: View {
        @EnvironmentObject private var adby: AdbyModel
        @ObservedObject var inspector: PageInspectorModel

        var body: some View {
            HStack {
                Text(inspector.status).lineLimit(1).truncationMode(.tail).help(inspector.status)
                Spacer(minLength: 8)
                if !adby.selectedDeviceReady {
                    Text(L("No online device selected")).foregroundStyle(Theme.warning).lineLimit(1)
                } else if !inspector.backend.isEmpty {
                    Text(L("Layout source: %@", inspector.backend)).lineLimit(1)
                }
            }
            .font(AppFont.caption)
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Theme.panel)
        }
    }

    /// A real layout column (not an overlay) so neighbouring views never steal its hit area.
    /// Moves the boundary between screenshot and details, keeping the column width.
    struct SplitHandle: View {
        @ObservedObject var inspector: PageInspectorModel
        let screenWidth: CGFloat
        let inspectorWidth: CGFloat
        let height: CGFloat
        @AppStorage(WorkspaceFrames.mirrorWidthKey) private var mirrorWidth = WorkspaceFrames.defaultMirrorWidth
        @AppStorage(WorkspaceFrames.inspectorWidthKey) private var storedInspectorWidth = WorkspaceFrames.defaultInspectorWidth
        @State private var start: (screen: CGFloat, inspector: CGFloat)?

        var body: some View {
            ZStack {
                Theme.canvas
                Rectangle().fill(Theme.separator).frame(width: 1)
                SplitHandleTracker(
                    onDrag: { dx in
                        let origin = start ?? (screenWidth, inspectorWidth)
                        if start == nil { start = origin }
                        let total = origin.screen + origin.inspector
                        let minScreen = InspectorPane.minCanvasWidth
                        let minInspector = CGFloat(WorkspaceFrames.inspectorWidthRange.lowerBound)
                        let screen = min(max(origin.screen + dx, minScreen), max(minScreen, total - minInspector))
                        set(screen: screen, total: total)
                    },
                    onEnd: { start = nil },
                    onDoubleClick: {
                        let total = screenWidth + inspectorWidth
                        let fit = InspectorPane.fittedCanvasWidth(pixelSize: inspector.pixelSize, height: height)
                        let minInspector = CGFloat(WorkspaceFrames.inspectorWidthRange.lowerBound)
                        set(screen: min(max(fit, InspectorPane.minCanvasWidth), max(InspectorPane.minCanvasWidth, total - minInspector)), total: total)
                    })
            }
            .frame(width: CGFloat(WorkspaceFrames.inspectorSplitWidth))
        }

        private func set(screen: CGFloat, total: CGFloat) {
            mirrorWidth = Double(screen)
            storedInspectorWidth = Double(total - screen)
        }
    }

    /// Monitors and caches that only exist while inspect mode shows.
    struct Lifecycle: ViewModifier {
        @ObservedObject var inspector: PageInspectorModel

        func body(content: Content) -> some View {
            content
                .background(ReviewInspectorWindowLifecycle(inspector: inspector))
                .onAppear {
                    inspector.inspectModeActive = true
                    inspector.startModifierMonitor()
                    inspector.startKeyMonitor()
                    if inspector.screenshot != nil { inspector.searchSources() }
                }
                .onDisappear {
                    inspector.inspectModeActive = false
                    inspector.stopModifierMonitor()
                    inspector.stopKeyMonitor()
                    inspector.reviewImageCache.removeAll()
                    inspector.cancelSourceSearch()
                }
        }
    }
}

struct InspectorAnnotationRefreshButton: View {
    let isAnnotating: Bool
    let canCapture: Bool
    let action: () -> Void

    var body: some View {
        if isAnnotating {
            Button(action: action) { Label(L("Refresh Page"), systemImage: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .disabled(!canCapture)
                .help(L("Read the page now shown on the phone and keep annotating in this review (⌘R)"))
        }
    }
}

/// Small preview of a bitmap resource; XML drawables (vectors, shapes, selectors) get a label.
private struct DrawableThumbnail: View {
    let file: PageInspection.DrawableFile
    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        Group {
            if file.isBitmap, let image = Self.image(file.path) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Text(file.fileExtension.uppercased()).font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(width: 22, height: 22)
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.gray.opacity(0.18)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.separator))
        .help(file.isBitmap ? file.qualifier : L("XML drawable in %@ (vector, shape or selector); click the file name on the right to open it", file.qualifier))
    }

    private static func image(_ path: String) -> NSImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}
/// Capsule naming the module that defines a resource; highlights on hover and opens the file.
private struct DefinitionChip: View {
    let label: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(label)
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(hovering ? 1 : 0)
            }
            .font(.system(size: 12, design: .monospaced))
            .lineLimit(1)
            .foregroundStyle(hovering ? Theme.accent : Theme.secondaryText)
            .padding(.leading, 7)
            .padding(.trailing, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(hovering ? Theme.accent.opacity(0.14) : Theme.separator.opacity(0.55)))
            .overlay(Capsule().stroke(hovering ? Theme.accent.opacity(0.45) : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(AdbyMotion.instant.animation, value: hovering)
        .help(help)
    }
}

/// AppKit mouse tracking for the split handle: gives the resize cursor via
/// cursor rects and reports horizontal drag distance from mouse-down.
private struct SplitHandleTracker: NSViewRepresentable {
    var onDrag: (CGFloat) -> Void
    var onEnd: () -> Void
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> TrackerView {
        let view = TrackerView()
        view.toolTip = L("Drag to resize the screenshot; double-click to fit the device height again")
        return view
    }

    func updateNSView(_ view: TrackerView, context: Context) {
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.onDoubleClick = onDoubleClick
    }

    final class TrackerView: NSView {
        var onDrag: (CGFloat) -> Void = { _ in }
        var onEnd: () -> Void = {}
        var onDoubleClick: () -> Void = {}
        private var startX: CGFloat?

        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { onDoubleClick(); startX = nil; return }
            startX = event.locationInWindow.x
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startX else { return }
            onDrag(event.locationInWindow.x - startX)
        }

        override func mouseUp(with event: NSEvent) {
            if startX != nil { onEnd() }
            startX = nil
        }
    }
}

// MARK: Screenshot

struct ScreenshotCanvas: View {
    @ObservedObject var inspector: PageInspectorModel
    /// Region being drawn in annotate mode, in view points.
    @State private var dragRect: CGRect?
    @State private var lastDragEnd = Date.distantPast

    var body: some View {
        GeometryReader { geo in
            if let image = inspector.screenshot, inspector.pixelSize.width > 0 {
                let px = inspector.pixelSize
                let scale = min((geo.size.width - 24) / px.width, (geo.size.height - 24) / px.height)
                let size = CGSize(width: px.width * scale, height: px.height * scale)
                ZStack(alignment: .topLeading) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size.width, height: size.height)
                    overlay(scale: scale)
                        .frame(width: size.width, height: size.height, alignment: .topLeading)
                        .allowsHitTesting(false)
                    if let dragRect {
                        Rectangle()
                            .fill(Color.orange.opacity(0.12))
                            .overlay(Rectangle().stroke(Color.orange, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
                            .frame(width: dragRect.width, height: dragRect.height)
                            .offset(x: dragRect.minX, y: dragRect.minY)
                            .allowsHitTesting(false)
                    }
                    RightClickCatcher { p in inspector.annotate(atPixelX: Int(p.x / scale), y: Int(p.y / scale)) }
                        .frame(width: size.width, height: size.height)
                    pins(scale: scale, size: size)
                    if inspector.annotating {
                        Text(L("Annotation mode · click a view or drag to select a region · A to exit"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange.opacity(0.9)))
                            .frame(width: size.width)
                            .offset(y: 6)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .overlay(inspector.annotating ? Rectangle().stroke(Color.orange, lineWidth: 2).allowsHitTesting(false) : nil)
                .background(ReviewAnnotationPopover(inspector: inspector, anchorRect: anchorRect(scale: scale, size: size)))
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): inspector.hovered = inspector.node(atPixelX: Int(p.x / scale), y: Int(p.y / scale))
                    case .ended: inspector.hovered = nil
                    }
                }
                .gesture(SpatialTapGesture().onEnded { value in
                    // A finished region drag can also end as a tap.
                    guard Date().timeIntervalSince(lastDragEnd) > 0.3 else { return }
                    inspector.click(pixelX: Int(value.location.x / scale), y: Int(value.location.y / scale))
                })
                .simultaneousGesture(regionDrag(scale: scale, size: size), including: inspector.annotating ? .all : .subviews)
                .shadow(color: .black.opacity(0.15), radius: 6)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "iphone.gen3").font(.system(size: 40)).foregroundStyle(Theme.secondaryText)
                    Text(inspector.isCapturing ? L("Capturing…") : L("Open the page to inspect on the phone, then click Capture Page"))
                        .foregroundStyle(Theme.secondaryText)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    private func anchorRect(scale: CGFloat, size: CGSize) -> CGRect {
        guard let b = inspector.draft?.target.screenshotBounds else { return CGRect(x: size.width / 2, y: size.height / 2, width: 1, height: 1) }
        return rect(b, scale).intersection(CGRect(origin: .zero, size: size)).standardized
    }

    private func regionDrag(scale: CGFloat, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                guard inspector.annotating, inspector.draft == nil else { return }
                dragRect = CGRect(x: min(value.startLocation.x, value.location.x), y: min(value.startLocation.y, value.location.y),
                                  width: abs(value.location.x - value.startLocation.x), height: abs(value.location.y - value.startLocation.y))
                    .intersection(CGRect(origin: .zero, size: size))
            }
            .onEnded { value in
                guard dragRect != nil else { return }
                dragRect = nil
                lastDragEnd = Date()
                let px = inspector.pixelSize
                let region = DesignReview.region(from: (Int(value.startLocation.x / scale), Int(value.startLocation.y / scale)),
                                                 to: (Int(value.location.x / scale), Int(value.location.y / scale)),
                                                 screenWidth: Int(px.width), screenHeight: Int(px.height))
                inspector.beginRegionAnnotation(region)
            }
    }

    /// Numbered pins and boxes for the current page's annotations; click selects and edits.
    @ViewBuilder private func pins(scale: CGFloat, size: CGSize) -> some View {
        let annotations = inspector.currentPageAnnotations
        let px = inspector.pixelSize
        let radius = CGFloat(ReviewRenderer.pinRadius(screenWidth: Int(px.width)))
        ForEach(annotations) { a in
            let r = rect(a.target.screenshotBounds, scale)
            let focused = inspector.focusedAnnotationID == a.id
            Rectangle()
                .fill(a.target.kind == .measure ? Color.clear : a.severity.color.opacity(focused ? 0.22 : 0.10))
                .overlay(Rectangle().stroke(a.severity.color.opacity(focused ? 1 : 0.7),
                                            style: StrokeStyle(lineWidth: focused ? 2 : 1, dash: a.target.kind == .node ? [] : [5, 3])))
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
                .allowsHitTesting(false)
        }
        let d = max(18, radius * 2 * scale)
        ForEach(annotations) { a in
            pinButton(a, at: pinPoint(a, radius: Int(radius), diameter: d, scale: scale, size: size), diameter: d)
        }
    }

    private func pinPoint(_ a: DesignReview.Annotation, radius: Int, diameter d: CGFloat, scale: CGFloat, size: CGSize) -> CGPoint {
        let px = inspector.pixelSize
        let c = DesignReview.pinCenter(for: a.target.screenshotBounds, radius: radius, screenWidth: Int(px.width), screenHeight: Int(px.height))
        let x = min(max(CGFloat(c.x) * scale, d / 2), size.width - d / 2)
        let y = min(max(CGFloat(c.y) * scale, d / 2), size.height - d / 2)
        return CGPoint(x: x, y: y)
    }

    private func pinButton(_ a: DesignReview.Annotation, at point: CGPoint, diameter: CGFloat) -> some View {
        let summary = a.comment.isEmpty ? a.acceptance : a.comment
        let help = "\(a.title)\n\(summary)\n" + L("Click to edit")
        return Button { inspector.editAnnotation(a.id) } label: {
            PinBadge(number: a.number, severity: a.severity, size: diameter, highlighted: inspector.focusedAnnotationID == a.id)
        }
        .buttonStyle(.plain)
        .help(help)
        .position(point)
    }

    @ViewBuilder private func measureOverlay(scale: CGFloat) -> some View {
        let lines = inspector.measureLines
        let transform = inspector.coordinateTransform
        let showLabels = inspector.compactMeasureSummary == nil
        Path { path in
            for line in lines {
                let a = transform.screenshotPoint(x: line.x1, y: line.y1).applying(.init(scaleX: scale, y: scale))
                let b = transform.screenshotPoint(x: line.x2, y: line.y2).applying(.init(scaleX: scale, y: scale))
                path.move(to: a); path.addLine(to: b)
                // End ticks perpendicular to the line.
                let horizontal = line.axis == .horizontal
                for p in [a, b] {
                    path.move(to: CGPoint(x: p.x - (horizontal ? 0 : 4), y: p.y - (horizontal ? 4 : 0)))
                    path.addLine(to: CGPoint(x: p.x + (horizontal ? 0 : 4), y: p.y + (horizontal ? 4 : 0)))
                }
            }
        }
        .stroke(Theme.danger, lineWidth: 1)
        if showLabels {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(inspector.dp(line.length))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .background(Theme.danger, in: RoundedRectangle(cornerRadius: 2))
                    .fixedSize()
                    .position(x: CGFloat(line.x1 + line.x2) / 2 * scale * transform.scaleX + (line.axis == .vertical ? 14 : 0),
                              y: CGFloat(line.y1 + line.y2) / 2 * scale * transform.scaleY - (line.axis == .horizontal ? 9 : 0))
            }
        }
    }

    private func rect(_ b: PageInspection.Rect, _ scale: CGFloat) -> CGRect {
        CGRect(x: CGFloat(b.x) * scale, y: CGFloat(b.y) * scale, width: CGFloat(b.width) * scale, height: CGFloat(b.height) * scale)
    }

    private func displayRect(_ b: PageInspection.Rect, _ scale: CGFloat) -> CGRect {
        let transform = inspector.coordinateTransform
        return CGRect(x: CGFloat(b.x) * transform.scaleX * scale, y: CGFloat(b.y) * transform.scaleY * scale,
                      width: CGFloat(b.width) * transform.scaleX * scale, height: CGFloat(b.height) * transform.scaleY * scale)
    }

    @ViewBuilder private func overlay(scale: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if inspector.showAllBounds {
                Path { path in
                    for node in inspector.visibleNodes {
                        if let bounds = inspector.displayBounds(of: node) { path.addRect(displayRect(bounds, scale)) }
                    }
                }
                .stroke(Color.pink.opacity(0.55), lineWidth: 0.5)
            }
            if let hovered = inspector.hovered, hovered !== inspector.selected,
               let b = inspector.displayBounds(of: hovered) {
                let r = displayRect(b, scale)
                Rectangle()
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
            }
            if let selected = inspector.selected, let b = inspector.displayBounds(of: selected) {
                let r = displayRect(b, scale)
                if let original = selected.bounds, original != b {
                    let raw = displayRect(original, scale)
                    Rectangle()
                        .stroke(Color.blue.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .frame(width: raw.width, height: raw.height)
                        .offset(x: raw.minX, y: raw.minY)
                }
                if let parent = selected.parent?.bounds {
                    let pr = displayRect(parent, scale)
                    Rectangle()
                        .stroke(Color.orange.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(width: pr.width, height: pr.height)
                        .offset(x: pr.minX, y: pr.minY)
                }
                Rectangle()
                    .fill(Color.blue.opacity(0.18))
                    .overlay(Rectangle().stroke(Color.blue, lineWidth: 1.5))
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                let overlapSuffix: String = {
                    guard inspector.measureRelation == .overlapping,
                          let overlap = inspector.measureOverlap,
                          !inspector.showEdgeOffsets else { return "" }
                    return " · " + L("Overlap %@ × %@ dp", inspector.dp(overlap.width), inspector.dp(overlap.height))
                }()
                let compactSuffix = inspector.compactMeasureSummary.map { " · \($0)" } ?? ""
                let labelBounds = inspector.measuredNode == nil ? b : (inspector.measureUnion ?? b)
                let lr = displayRect(labelBounds, scale)
                Text("\(inspector.dp(b.width)) × \(inspector.dp(b.height)) dp\(overlapSuffix)\(compactSuffix)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.blue, in: RoundedRectangle(cornerRadius: 3))
                    .fixedSize()
                    .offset(x: lr.minX, y: lr.minY >= 18 ? lr.minY - 18 : lr.maxY + 2)
            }
            if let other = inspector.measuredNode, let b = inspector.measureBounds(of: other) {
                let r = displayRect(b, scale)
                Rectangle()
                    .stroke(Theme.danger, lineWidth: 1.5)
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                if inspector.measureRelation == .overlapping, let overlap = inspector.measureOverlap, !inspector.showEdgeOffsets {
                    let o = displayRect(overlap, scale)
                    Rectangle()
                        .fill(Theme.danger.opacity(0.12))
                        .overlay(Rectangle().stroke(Theme.danger, lineWidth: 1))
                        .frame(width: o.width, height: o.height)
                        .offset(x: o.minX, y: o.minY)
                } else {
                    measureOverlay(scale: scale)
                }
            }
            if let picked = inspector.picked {
                let x = CGFloat(picked.x) * scale, y = CGFloat(picked.y) * scale
                Circle()
                    .stroke(Color.white, lineWidth: 2)
                    .background(Circle().stroke(Color.black.opacity(0.6), lineWidth: 3.5))
                    .frame(width: 10, height: 10)
                    .offset(x: x - 5, y: y - 5)
            }
        }
    }
}

// MARK: Sidebar

/// Sidebar type scale, one step above the app-wide `AppFont`.
private enum SideFont {
    static let label = Font.system(size: 14)
    static let value = Font.system(size: 15)
    static let mono = Font.system(size: 14, design: .monospaced)
    static let primary = Font.system(size: 16, weight: .semibold).monospacedDigit()
    static let secondary = Font.system(size: 13).monospacedDigit()
    static let caption = Font.system(size: 13)
    static let cardTitle = Font.system(size: 14, weight: .semibold)
    static let title = Font.system(size: 18, weight: .semibold)
    static let box = Font.system(size: 12, design: .monospaced)
}

private enum SidebarTab: Hashable { case properties, sources, review }

struct InspectorSidebar: View {
    @ObservedObject var inspector: PageInspectorModel
    let hasProject: Bool
    let width: CGFloat
    var pasteboard: NSPasteboard = .general
    @State private var tab = SidebarTab.properties
    @State private var expandedColorLists: Set<String> = []
    @State private var copiedToken: String?
    @AppStorage("adby.inspector.collapsedCards") private var collapsedRaw = ""

    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }
    private var twoColumns: Bool { width >= 760 }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch tab {
                    case .properties: propertiesTab
                    case .sources: sourcesTab
                    case .review: ReviewTab(inspector: inspector)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.canvas)
        .sheet(item: sheetDraft) { _ in AnnotationEditor(inspector: inspector) }
        .onChange(of: inspector.draft?.id) { _, id in
            if id != nil, inspector.draft?.presentation == .sheet { tab = .review }
        }
    }

    private var sheetDraft: Binding<ReviewDraft?> {
        Binding(get: { inspector.draft?.presentation == .sheet ? inspector.draft : nil },
                set: { if $0 == nil, inspector.draft?.presentation == .sheet { inspector.dismissDraft() } })
    }

    private var tabBar: some View {
        let count = inspector.sources.reduce(0) { $0 + $1.matches.count }
        let history = inspector.recentReviews.filter { $0.id != inspector.review.id }
        return HStack(spacing: 10) {
            Picker("", selection: $tab) {
                Text(L("Properties")).tag(SidebarTab.properties)
                Text(count > 0 ? L("Source (%@)", count) : L("Source")).tag(SidebarTab.sources)
                Text(inspector.review.annotationCount > 0 ? L("Annotations (%@)", inspector.review.annotationCount) : L("Annotations")).tag(SidebarTab.review)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            ProgressView().controlSize(.small).scaleEffect(0.6)
                .frame(width: 14, height: 14)
                .opacity(inspector.isSearching ? 1 : 0)
                .accessibilityHidden(!inspector.isSearching)
            Spacer()
            Button(L("Copy Review")) {
                Task { await inspector.copyReviewMarkdown(to: pasteboard) }
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityLabel(L("Copy as Markdown"))
            .help(L("Copy for an agent; images use absolute local paths"))
            .disabled(!inspector.reviewReady || (inspector.review.annotationCount == 0 && !inspector.draftHasContent))
            Menu {
                ForEach(history) { review in
                    Button(L("%@ · %@ annotations · %@", review.displayTitle, review.annotationCount,
                             ReviewTab.dateFormatter.string(from: review.updatedAt))) {
                        Task { if await inspector.openReview(review.id) { tab = .review } }
                    }
                }
            } label: {
                Label(L("Review History"), systemImage: "clock.arrow.circlepath").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L("Review History"))
            .disabled(!inspector.reviewReady || inspector.isReviewBusy || history.isEmpty)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Theme.panel)
    }

    // MARK: Building blocks

    private func toggle(_ id: String) {
        var set = collapsed
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        collapsedRaw = set.sorted().joined(separator: ",")
    }

    private func card<Content: View, Trailing: View>(
        _ id: String, _ title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let open = !collapsed.contains(id)
        let body = content()
        let accessory = trailing()
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { withAdbyMotion(.snappy) { toggle(id) } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.secondaryText)
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 10)
                        Text(title).font(SideFont.cardTitle)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                accessory
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            if open {
                Divider()
                VStack(alignment: .leading, spacing: 9) { body }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .glassCard()
    }

    private func card<Content: View>(_ id: String, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        card(id, title, trailing: { EmptyView() }, content: content)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(SideFont.label)
            .foregroundStyle(Theme.secondaryText)
            .frame(width: 78, alignment: .leading)
    }

    /// Starts an annotation on the selected view focused on one property.
    private func annotate(_ key: String) -> (() -> Void)? {
        guard let node = inspector.selected, inspector.screenshot != nil else { return nil }
        return { inspector.beginAnnotation(node: node, focus: key) }
    }

    /// Label + text value.
    private func row(_ title: String, _ value: String, mono: Bool = false, annotate: (() -> Void)? = nil) -> some View {
        AnnotatableRow(action: annotate) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                label(title)
                Text(value.isEmpty ? "—" : value)
                    .font(mono ? SideFont.mono : SideFont.value)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Label + prominent design value (dp/sp) + dimmed raw value (px).
    private func metric(_ title: String, _ primary: String, _ secondary: String? = nil, annotate: (() -> Void)? = nil) -> some View {
        AnnotatableRow(action: annotate) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                label(title)
                Text(primary).font(SideFont.primary).textSelection(.enabled)
                if let secondary {
                    Text(secondary).font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Four edge values in one line, collapsed to one when all edges match.
    private func insets(_ title: String, _ i: PageInspection.Insets, annotate: (() -> Void)? = nil) -> some View {
        AnnotatableRow(action: annotate) { insetsContent(title, i) }
    }

    private func insetsContent(_ title: String, _ i: PageInspection.Insets) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            label(title)
            if i.left == i.top && i.top == i.right && i.right == i.bottom {
                Text(L("All sides")).font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
                Text(inspector.dp(i.left)).font(SideFont.primary)
            } else {
                ForEach([(L("L"), i.left), (L("T"), i.top), (L("R"), i.right), (L("B"), i.bottom)], id: \.0) { name, px in
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(name).font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
                        Text(inspector.dp(px)).font(SideFont.primary)
                    }
                }
            }
            Text("dp").font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 0)
        }
        .textSelection(.enabled)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(SideFont.caption).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    private func infoIcon(_ help: String) -> some View {
        Image(systemName: "info.circle")
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
            .help(help)
    }

    private func copy(_ value: String, token: String) {
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        withAdbyMotion(.instant) { copiedToken = token }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedToken == token { withAdbyMotion(.gentle) { copiedToken = nil } }
        }
    }

    private func copyButton(_ value: String) -> some View {
        let token = "value:" + value
        let copied = copiedToken == token
        return Button { copy(value, token: token) } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .foregroundStyle(copied ? Theme.success : Theme.secondaryText)
                .frame(width: 16)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(L("Copy %@", value))
        .help(L("Copy %@", value))
    }
    private static var interactionHelp: String {
        L("Hover to preview, click to select and pick a color, right-click to annotate; the orange dashed box is the parent. After selecting, ⇧-click another view to pin a spacing measurement, or hold ⌥ and hover to measure temporarily.")
    }

    // MARK: Properties tab

    @ViewBuilder private var propertiesTab: some View {
        pageCard
        if let node = inspector.selected {
            selectionHeader(node)
            if twoColumns {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 12) {
                        sizeCard(node)
                        boxModelCard(node)
                        spacingCard
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: 12) {
                        textCard(node)
                        colorCard(node)
                        imageCard(node)
                        ancestryCard(node)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                sizeCard(node)
                boxModelCard(node)
                spacingCard
                textCard(node)
                colorCard(node)
                imageCard(node)
                ancestryCard(node)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("No View Selected")).font(SideFont.cardTitle)
                note(L("Click a view in the screenshot on the left to see its properties.") + " " + Self.interactionHelp)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
    }

    /// What changed since the previous capture of the same page and backend.
    /// Rendered inside the page card so a first capture keeps the exact same
    /// layout; diffing is a review aid, not an annotation.
    @ViewBuilder private var diffRows: some View {
        if let diff = inspector.snapshotDiff {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Since Last Capture")).font(SideFont.cardTitle)
                if diff.isIdentical {
                    note(L("No changes since the previous capture"))
                } else {
                    Text(diff.summary).font(SideFont.value)
                    ForEach(Array(diff.changes.prefix(8).enumerated()), id: \.offset) { _, change in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(Self.diffSymbol(change.kind))
                                .font(SideFont.mono)
                                .foregroundStyle(Self.diffColor(change.kind))
                                .frame(width: 14, alignment: .leading)
                            Text(change.key)
                                .font(SideFont.mono)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(change.className)
                            Spacer(minLength: 6)
                            if let detail = change.detail {
                                Text(detail)
                                    .font(SideFont.secondary)
                                    .foregroundStyle(Theme.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                    if diff.changes.count > 8 {
                        note(L("%@ more changes", diff.changes.count - 8))
                    }
                }
            }
        }
    }

    private static func diffSymbol(_ kind: SnapshotDiff.Kind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "−"
        case .moved: return "↔"
        case .resized: return "⤢"
        case .textChanged: return "T"
        case .visibilityChanged: return "◐"
        }
    }

    private static func diffColor(_ kind: SnapshotDiff.Kind) -> Color {
        switch kind {
        case .added: return Theme.success
        case .removed: return Theme.danger
        case .moved: return Theme.warning
        case .resized: return Theme.accent
        case .textChanged: return Theme.secondaryText
        case .visibilityChanged: return Theme.warning
        }
    }

    private var pageCard: some View {
        card("page", L("Page")) {
            if let activity = inspector.activity {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    label("Activity")
                    pageClassName(activity.simpleName)
                }
                if inspector.fragments.isEmpty {
                    if !inspector.fragmentStatus.isEmpty {
                        row("Fragment", inspector.fragmentStatus)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        label("Fragment")
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(inspector.fragments.enumerated()), id: \.offset) { _, f in
                                pageClassName(f.name.split(separator: ".").last.map(String.init) ?? f.name)
                            }
                        }
                    }
                }
            } else {
                row("Activity", inspector.capturedSerial.isEmpty ? "" : L("Not identified"))
            }
            if let density = inspector.density {
                metric(L("Screen"), "\(Int(inspector.pixelSize.width)) × \(Int(inspector.pixelSize.height)) px",
                       "\(density) dpi · 1dp = \(String(format: "%.3g", Double(density) / 160)) px")
            }
            if !inspector.backend.isEmpty {
                row(L("Page Type"), inspector.pageKindLabel, mono: true)
                row(L("Bounds"), "\(inspector.boundsKindLabel) · \(inspector.boundsCompletenessLabel)", mono: true)
                if let fontScale = inspector.snapshot?.coordinateSpace?.fontScale {
                    row(L("Font scale"), String(format: "%.2g", fontScale), mono: true)
                }
                if inspector.captureStability != .unknown {
                    row(L("Stability"), inspector.captureStabilityLabel, mono: true)
                }
                if inspector.captureStability == .changed {
                    note(L("The page changed while capturing; measurements may be offset."))
                }
                if inspector.boundsKind == .accessibility || inspector.visibleNodes.contains(where: { $0.boundsKind == .accessibility }) {
                    Toggle(L("Tighten accessibility boxes to visible content"),
                           isOn: $inspector.tightenAccessibilityToContent)
                        .toggleStyle(.checkbox).font(SideFont.caption)
                    if inspector.tightenAccessibilityToContent {
                        note(L("Estimated from the screenshot; not a layout value. Automatic verification stays manual."))
                    }
                }
            }
            diffRows
        }
    }

    private func pageClassName(_ name: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(name)
                .font(SideFont.mono)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(name)
            copyButton(name)
            Spacer(minLength: 0)
        }
    }

    private func selectionHeader(_ node: PageInspection.Node) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(node.simpleClassName).font(SideFont.title)
                    if !node.idName.isEmpty {
                        Text("#" + node.idName).font(SideFont.title.weight(.regular)).foregroundStyle(Theme.accent)
                    }
                }
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
                Text(node.className).font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
                    .lineLimit(1).truncationMode(.head).textSelection(.enabled)
                let owner = inspector.selectedOwner.map { $0.name + ($0.tag.isEmpty ? "" : " (\($0.tag))") }
                    ?? (inspector.fragments.isEmpty ? nil : L("Activity (not in a visible Fragment)"))
                if let owner {
                    Text(L("Owned by %@", owner)).font(SideFont.caption).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            infoIcon(Self.interactionHelp)
            Button { inspector.beginAnnotation(node: node, focus: nil) } label: { Label(L("Annotate"), systemImage: "text.bubble") }
                .controlSize(.small)
                .disabled(inspector.screenshot == nil)
                .help(L("Annotate this view (in annotation mode you can also just click the view)"))
            Button(L("Copy for Design")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(inspector.summary(for: node), forType: .string)
            }
            .controlSize(.small)
            .help(L("Copy a text description of size, position, spacing, colors and more"))
        }
        .padding(.horizontal, 2)
    }

    private func sizeCard(_ node: PageInspection.Node) -> some View {
        card("size", L("Size & Position")) {
            let shownKind = inspector.displayBoundsKind(for: node)
            if let b = inspector.displayBounds(of: node) {
                row(L("Bounds Source"), "\(inspector.boundsLabel(for: shownKind)) · \(inspector.boundsCompletenessLabel(for: node))", mono: true)
                if shownKind == .visualEstimate {
                    note(L("Estimated from the screenshot; not a layout value. Automatic verification stays manual."))
                } else if shownKind == .accessibility && inspector.tightenAccessibilityToContent {
                    note(L("No visible content estimate for this node; using the accessibility box."))
                }
                metric(L("Width × Height"), "\(inspector.dp(b.width)) × \(inspector.dp(b.height)) dp", "\(b.width) × \(b.height) px", annotate: annotate("size"))
                metric(L("Position"), "x \(inspector.dp(b.x))  y \(inspector.dp(b.y)) dp", "\(b.x), \(b.y) px", annotate: annotate("position"))
                if inspector.canCycleCandidates {
                    HStack(spacing: 6) {
                        Text(L("Overlapping targets")).font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
                        Spacer()
                        Button { inspector.cycleCandidate(by: -1) } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(.borderless)
                            .help(L("Click again at the same point or use the arrows to cycle overlapping views"))
                        Text("\((inspector.currentPickCandidateIndex ?? 0) + 1) / \(inspector.pickCandidates.count)")
                            .font(SideFont.mono).foregroundStyle(Theme.secondaryText)
                        Button { inspector.cycleCandidate(by: 1) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(.borderless)
                            .help(L("Click again at the same point or use the arrows to cycle overlapping views"))
                    }
                }
                if let p = node.parent?.bounds, shownKind != .visualEstimate {
                    insets(node.hasViewProperties ? L("Inset in Parent") : L("Accessibility edge offsets in parent"),
                           .init(left: b.x - p.x, top: b.y - p.y, right: p.maxX - b.maxX, bottom: p.maxY - b.maxY),
                           annotate: node.hasViewProperties ? annotate("parentInset") : nil)
                    if !node.hasViewProperties {
                        note(L("The accessibility parent is not necessarily the layout parent; do not treat these offsets as design spacing."))
                    }
                }
            } else {
                note(L("This view has no screen coordinates"))
            }
            if let w = node.layoutWidth, let h = node.layoutHeight {
                row(L("Layout Params"), "\(layoutSize(w)) × \(layoutSize(h))", mono: true, annotate: annotate("layoutParams"))
            }
            if let a = node.alpha, a < 1 { metric(L("Alpha"), PageInspection.formatDP(a * 100) + "%", annotate: annotate("alpha")) }
            if let v = node.visibility, v != "VISIBLE" { row(L("Visibility"), v, mono: true, annotate: annotate("visibility")) }
        }
    }

    private func layoutSize(_ value: String) -> String {
        switch value {
        case "MATCH_PARENT": return "match_parent"
        case "WRAP_CONTENT": return "wrap_content"
        default: return Int(value).map { inspector.dp($0) + "dp" } ?? value
        }
    }

    // Box model

    @ViewBuilder private func boxModelCard(_ node: PageInspection.Node) -> some View {
        if node.hasViewProperties, let b = node.bounds {
            card("box", L("Box Model"), trailing: {
                let keys = [("margin", L("Margin"), node.margins), ("padding", L("Padding"), node.padding)].filter { !($0.2?.isZero ?? true) }
                if !keys.isEmpty, inspector.screenshot != nil {
                    Menu {
                        ForEach(keys, id: \.0) { key, title, _ in
                            Button(L("Annotate %@", title)) { inspector.beginAnnotation(node: node, focus: key) }
                        }
                    } label: { Image(systemName: "text.bubble") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help(L("Annotate margin or padding"))
                }
                Text("dp").font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
            }) {
                let m = node.margins, p = node.padding
                let cw = b.width - (p?.left ?? 0) - (p?.right ?? 0)
                let ch = b.height - (p?.top ?? 0) - (p?.bottom ?? 0)
                boxLayer(L("Margin"), .orange, m, dashed: true) {
                    boxLayer(L("Padding"), .green, p, dashed: false) {
                        Text("\(inspector.dp(cw)) × \(inspector.dp(ch))")
                            .font(SideFont.box.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity)
                            .background(Color.blue.opacity(0.16))
                            .overlay(Rectangle().stroke(Color.blue.opacity(0.6), lineWidth: 1))
                            .help(L("Content area = view size minus padding"))
                    }
                }
            }
        } else if node.bounds != nil, inspector.backend.hasPrefix("android layout") || inspector.backend.hasPrefix("uiautomator") {
            card("box", L("Box Model")) {
                note(L("This layout comes from the accessibility tree, which has no margin, padding, text size or similar properties. The View tree is read automatically for debug builds not attached to the Android Studio debugger."))
            }
        }
    }

    private func boxLayer<Inner: View>(_ title: String, _ color: Color, _ i: PageInspection.Insets?, dashed: Bool,
                                       @ViewBuilder inner: () -> Inner) -> some View {
        let value: (Int?) -> String = { px in
            guard let px else { return "?" }
            return inspector.dp(px)
        }
        return VStack(spacing: 3) {
            Text(value(i?.top))
            HStack(spacing: 4) {
                Text(value(i?.left)).frame(minWidth: 34)
                inner()
                Text(value(i?.right)).frame(minWidth: 34)
            }
            Text(value(i?.bottom))
        }
        .font(SideFont.box)
        .padding(.horizontal, 4)
        .padding(.top, 16)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.12))
        .overlay(Rectangle().stroke(color.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: dashed ? [4, 3] : [])))
        .overlay(alignment: .topLeading) {
            Text(title).font(.system(size: 11)).foregroundStyle(Theme.secondaryText).padding(.leading, 5).padding(.top, 2)
        }
    }

    // Text

    @ViewBuilder private func textCard(_ node: PageInspection.Node) -> some View {
        if !node.text.isEmpty || !node.contentDescription.isEmpty || node.textSizeSP != nil {
            card("text", L("Text")) {
                if !node.text.isEmpty {
                    row(L("Content"), node.text, annotate: annotate("text"))
                }
                if !node.contentDescription.isEmpty { row(L("Description"), node.contentDescription, annotate: annotate("contentDescription")) }
                if let sp = node.textSizeSP, let px = node.textSizePx {
                    let style = node.typefaceStyle.flatMap { $0 == "NORMAL" ? nil : $0 }
                    metric(L("Text Size"), "\(PageInspection.formatDP(sp)) sp",
                           "\(PageInspection.formatDP(px)) px" + (style.map { " · \($0)" } ?? ""), annotate: annotate("textSize"))
                }
            }
        }
    }

    // Colors

    @ViewBuilder private func colorCard(_ node: PageInspection.Node) -> some View {
        let text = node.textColor
        let background = node.backgroundColor.flatMap { $0 == 0 ? nil : $0 }
        if text != nil || background != nil || inspector.picked != nil {
            card("color", L("Color")) {
                if let c = text { argbColor(L("Text Color"), c, key: "textColor") }
                if let c = background { argbColor(L("Background"), c, key: "background") }
                if let c = inspector.picked {
                    colorBlock(L("Picked Color"), Color(nsColor: c.nsColor), c.hex, detail: "RGB \(c.red), \(c.green), \(c.blue)", key: "pickedColor",
                               help: L("Screenshot pixel value; translucent, gradient or shadow areas show the blended color. Resources match within ±4, opaque colors only."),
                               matches: inspector.colorMatches,
                               emptyNote: !hasProject ? nil : inspector.colorIndexSize == 0 ? L("No color resources indexed in the project") :
                                   L("Indexed %@ colors, none are close. If theme colors live in a dependency, add its source directory to sourceRoots in .adby.json", inspector.colorIndexSize))
                }
            }
        }
    }

    private func argbColor(_ title: String, _ argb: UInt32, key: String) -> some View {
        let alpha = CGFloat(argb >> 24) / 255
        return colorBlock(title, Color(nsColor: Theme.hex(argb & 0xFFFFFF).withAlphaComponent(alpha)),
                          PageInspection.hexARGB(argb),
                          detail: alpha < 1 ? L("Opacity %@%%", Int((alpha * 100).rounded())) : nil, key: key,
                          help: nil, matches: inspector.colorMatches(for: argb), emptyNote: nil)
    }

    private func colorBlock(_ title: String, _ swatch: Color, _ hex: String, detail: String?, key: String, help: String?,
                            matches: [PageInspection.ColorMatch], emptyNote: String?) -> some View {
        let expanded = expandedColorLists.contains(title)
        let groups = PageInspection.groupColorMatches(matches)
        let shown = expanded ? groups : Array(groups.prefix(2))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                label(title)
                RoundedRectangle(cornerRadius: 4)
                    .fill(swatch)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.separator))
                    .frame(width: 30, height: 22)
                Text(hex).font(SideFont.mono.weight(.semibold)).textSelection(.enabled)
                if let detail { Text(detail).font(SideFont.secondary).foregroundStyle(Theme.secondaryText) }
                if let help { infoIcon(help) }
                Spacer(minLength: 0)
                copyButton(hex)
                if let action = annotate(key) {
                    Button(action: action) { Image(systemName: "text.bubble").foregroundStyle(Theme.secondaryText) }
                        .buttonStyle(.borderless)
                        .help(L("Annotate %@: the actual value and matched resource names are filled in automatically", title))
                }
            }
            Group {
                ForEach(shown, id: \.displayName) { colorGroupRow($0) }
                if groups.count > 2 {
                    Button(expanded ? L("Show Less") : L("%@ more resources with the same color", groups.count - 2)) {
                        withAdbyMotion(.snappy) {
                            if expanded { expandedColorLists.remove(title) } else { expandedColorLists.insert(title) }
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(SideFont.caption)
                    .foregroundStyle(Theme.accent)
                }
                if matches.isEmpty, let emptyNote { note(emptyNote) }
            }
            .padding(.leading, 86)
        }
    }

    /// One resource name; each definition is a module chip that opens its file.
    private func colorGroupRow(_ group: PageInspection.ColorGroup) -> some View {
        let first = group.resources[0]
        let token = "res:" + group.displayName
        let copied = copiedToken == token
        let definitions = group.resources.map { r -> Definition in
            let module = inspector.moduleName(r.path)
            return Definition(resource: r, label: PageInspection.definitionLabel(module: module, qualifier: r.qualifier),
                              help: "\(module) · \(r.qualifier)\n\(inspector.relativePath(r.path)):\(r.line)\n\(r.rawValue)\n" + L("Click to open the file"))
        }
        let inline = definitions.count > 3 ? Array(definitions.prefix(2)) : definitions
        let overflow = definitions.count > 3 ? Array(definitions.dropFirst(2)) : []
        return HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(nsColor: Theme.hex((first.argb ?? 0) & 0xFFFFFF)))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.separator))
                .frame(width: 14, height: 14)
            Button { copy(group.displayName, token: token) } label: {
                HStack(spacing: 4) {
                    Text(group.displayName)
                        .font(SideFont.mono)
                        .foregroundStyle(copied ? Theme.success : Theme.accent)
                        .lineLimit(1).truncationMode(.middle)
                    if copied {
                        Text(L("Copied")).font(SideFont.secondary).foregroundStyle(Theme.success)
                            .transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Click to copy %@", group.displayName))
            .layoutPriority(1)
            if group.distance != 0 {
                Text("≈\(group.distance)").font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
                    .help(L("Maximum channel difference from the picked color"))
            }
            Spacer(minLength: 6)
            ForEach(inline, id: \.resource.locationKey) { d in
                DefinitionChip(label: d.label, help: d.help) { open(d.resource) }
            }
            if !overflow.isEmpty {
                Menu {
                    ForEach(overflow, id: \.resource.locationKey) { d in
                        Button(d.label) { open(d.resource) }
                    }
                } label: {
                    Text("+\(overflow.count)").font(.system(size: 12, design: .monospaced))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L("%@ more definitions", overflow.count))
            }
        }
        .contextMenu {
            Button(L("Copy Resource Name %@", first.name)) { copy(first.name, token: token) }
            Button(L("Copy Reference %@", group.displayName)) { copy(group.displayName, token: token) }
            Divider()
            ForEach(definitions, id: \.resource.locationKey) { d in
                Menu(d.label) {
                    Button(L("Open File")) { open(d.resource) }
                    Button(L("Copy Path:Line")) { copy("\(d.resource.path):\(d.resource.line)", token: token) }
                    Button(L("Show in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: d.resource.path)])
                    }
                }
            }
        }
    }

    private struct Definition {
        let resource: PageInspection.ColorResource
        let label: String
        let help: String
    }

    private func open(_ r: PageInspection.ColorResource) {
        SourceBrowser.shared.open(path: r.path, line: r.line)
    }

    // Image resources

    @ViewBuilder private func imageCard(_ node: PageInspection.Node) -> some View {
        if node.isImageView || !inspector.drawables.isEmpty {
            card("image", L("Image Resources"), trailing: {
                if let action = annotate("drawable"), !inspector.drawables.isEmpty {
                    Button(action: action) { Image(systemName: "text.bubble").foregroundStyle(Theme.secondaryText) }
                        .buttonStyle(.borderless)
                        .help(L("Annotate image: resource names and their layout are filled in automatically"))
                }
                infoIcon(L("Found statically from the layout element declaring this id (src, srcCompat, background, tint and similar attributes) and from code lines mentioning it (R.drawable.x). Images loaded at runtime (Glide and the like) or resources passed through variables are not found."))
            }) {
                if let text = inspector.drawableNote { note(text) }
                if inspector.drawables.isEmpty { note(imageEmptyNote(node)) }
                ForEach(inspector.drawables) { drawableRow($0) }
            }
        }
    }

    private func imageEmptyNote(_ node: PageInspection.Node) -> String {
        if !hasProject { return L("After you choose an Android project in the main window, the image resources this view uses are looked up in layouts and code") }
        if node.idName.isEmpty { return L("This view has no id, so its images can't be located in layouts") }
        if inspector.isSearching { return L("Looking up…") }
        return L("No local image set on #%@ was found in layouts or code: it may be loaded at runtime (Glide, network images) or set through variables, menus or themes", node.idName)
    }

    private func drawableRow(_ usage: PageInspectorModel.DrawableUsage) -> some View {
        let ref = usage.ref
        let rawAttribute = ref.attribute.split(separator: ":").last.map(String.init) ?? ref.attribute
        let attribute = rawAttribute == "code" ? L("Code") : rawAttribute
        let token = "drawable:" + usage.id
        let copied = copiedToken == token
        let tint = ref.resourceType == "color" ? inspector.colorIndex.first { $0.name == ref.resourceName && $0.qualifier == "values" }?.argb
            : PageInspection.parseHexColor(ref.value)
        let inline = usage.files.count > 3 ? Array(usage.files.prefix(2)) : usage.files
        let overflow = usage.files.count > 3 ? Array(usage.files.dropFirst(2)) : []
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                label(attribute)
                if let tint {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(nsColor: Theme.hex(tint & 0xFFFFFF).withAlphaComponent(CGFloat(tint >> 24) / 255)))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Theme.separator))
                        .frame(width: 14, height: 14)
                } else if let file = usage.files.first {
                    DrawableThumbnail(file: file)
                }
                Button { copy(ref.value, token: token) } label: {
                    HStack(spacing: 4) {
                        Text(ref.value).font(SideFont.mono).foregroundStyle(copied ? Theme.success : Theme.accent)
                            .lineLimit(1).truncationMode(.middle)
                        if copied { Text(L("Copied")).font(SideFont.secondary).foregroundStyle(Theme.success) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Click to copy %@", ref.value))
                .layoutPriority(1)
                Spacer(minLength: 6)
                ForEach(inline, id: \.path) { f in
                    DefinitionChip(label: drawableChipLabel(f), help: inspector.relativePath(f.path) + "\n" + L("Click to open the file")) {
                        SourceBrowser.shared.open(path: f.path)
                    }
                }
                if !overflow.isEmpty {
                    Menu {
                        ForEach(overflow, id: \.path) { f in
                            Button(drawableChipLabel(f)) { SourceBrowser.shared.open(path: f.path) }
                        }
                    } label: {
                        Text("+\(overflow.count)").font(.system(size: 12, design: .monospaced))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L("%@ more files", overflow.count))
                }
            }
            Button { SourceBrowser.shared.open(path: ref.path, line: ref.line) } label: {
                Text((ref.origin == .layout ? L("Layout") : L("Code")) + " \(inspector.relativePath(ref.path)):\(ref.line)")
                    .font(SideFont.secondary)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1).truncationMode(.head)
            }
            .buttonStyle(.plain)
            .help(L("Open the file that sets this resource"))
            .padding(.leading, 86)
            if usage.files.isEmpty, ref.resourceType == "drawable" || ref.resourceType == "mipmap", !ref.value.hasPrefix("@android:") {
                note(L("Resource file not found in the project; it may be in a dependency")).padding(.leading, 86)
            }
        }
        .contextMenu {
            Button(L("Copy Resource Name %@", ref.resourceName ?? ref.value)) { copy(ref.resourceName ?? ref.value, token: token) }
            Button(L("Copy Reference %@", ref.value)) { copy(ref.value, token: token) }
            Button(L("Copy Path:Line")) { copy("\(ref.path):\(ref.line)", token: token) }
            if let file = usage.files.first {
                Divider()
                Button(L("Show Resource File in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) }
            }
        }
    }

    /// `app · xxhdpi`, `chat/impl · night`, `uikit` for the default folder.
    private func drawableChipLabel(_ f: PageInspection.DrawableFile) -> String {
        let module = inspector.moduleName(f.path).split(separator: "/").suffix(2).joined(separator: "/")
        let qualifier = f.qualifier.hasPrefix(f.type + "-") ? String(f.qualifier.dropFirst(f.type.count + 1)) : ""
        let kind = f.isBitmap ? "" : " · " + f.fileExtension
        return (qualifier.isEmpty ? module : module + " · " + qualifier) + kind
    }
    // Spacing

    private var spacingCard: some View {
        card("spacing", L("Measured Spacing"), trailing: {
            if inspector.measuredNode != nil, inspector.screenshot != nil {
                Button { inspector.beginMeasureAnnotation(line: nil) } label: { Label(L("Annotate Spacing"), systemImage: "text.bubble") }
                    .buttonStyle(.borderless).font(SideFont.caption)
                    .help(L("Record the measurement lines and values as one annotation"))
            }
            if let parent = inspector.selected?.parent, inspector.measuredNode !== parent {
                Button(L("Measure Parent")) { inspector.measureTarget = parent }
                    .buttonStyle(.borderless).font(SideFont.caption)
                    .help(L("Measure the inset to the orange dashed parent box, the outer background"))
            }
            if inspector.measureTarget != nil {
                Button(L("Clear")) { inspector.measureTarget = nil }
                    .buttonStyle(.borderless).font(SideFont.caption)
            }
            infoIcon(L("⇧-click another view to pin a measurement, or hold ⌥ and hover to measure temporarily. Red lines are drawn on the screenshot."))
        }) {
            if let other = inspector.measuredNode {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    label(L("Target"))
                    Text(other.idName.isEmpty ? other.simpleClassName : "#" + other.idName)
                        .font(SideFont.mono.weight(.semibold))
                        .foregroundStyle(Theme.danger)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let relation = inspector.measureRelation {
                    row(L("Relation"), inspector.relationLabel ?? relation.rawValue, mono: true)
                    if relation == .overlapping, let overlap = inspector.measureOverlap {
                        metric(L("Bounds overlap"), "\(inspector.dp(overlap.width)) × \(inspector.dp(overlap.height)) dp",
                               "\(overlap.width) × \(overlap.height) px")
                    }
                    if relation == .overlapping {
                        Toggle(L("Show edge offsets"), isOn: $inspector.showEdgeOffsets)
                            .toggleStyle(.checkbox).font(SideFont.caption)
                    }
                }
                let lines = inspector.measureLines
                if lines.isEmpty, inspector.measureRelation != .overlapping || inspector.showEdgeOffsets {
                    note(L("The edges of the two views coincide"))
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    metric(PageInspectorModel.label(for: line), "\(inspector.dp(line.length)) dp", "\(line.length) px",
                           annotate: inspector.screenshot == nil ? nil : { inspector.beginMeasureAnnotation(line: line) })
                }
                if inspector.measureRelation == .overlapping {
                    note(L("Edge offsets are not spacing. The rectangles overlap."))
                } else if inspector.measureRelation == .contains {
                    note(L("Offsets to the enclosing rectangle; these are the insets."))
                }
            } else {
                note(L("Not measured"))
            }
            if let node = inspector.selected {
                Divider()
                spacingEvidence(node, title: L("Selected View"))
                if let other = inspector.measuredNode {
                    Divider()
                    spacingEvidence(other, title: L("Target View"))
                }
                note(PageInspection.SpacingEvidence.explanation)
            }
        }
    }

    private func spacingEvidence(_ node: PageInspection.Node, title: String) -> some View {
        let evidence = PageInspection.SpacingEvidence(node: node)
        let name = node.idName.isEmpty ? node.simpleClassName : "#" + node.idName
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(title): \(name)").font(SideFont.mono.weight(.semibold))
                .textSelection(.enabled)
            if let offsets = evidence.parentOffsets, inspector.displayBoundsKind(for: node) != .visualEstimate {
                metric(node.hasViewProperties ? L("Measured Parent Edge Offsets") : L("Accessibility Parent Edge Offsets"),
                       inspector.insetsText(offsets))
            }
            Text(L("Runtime View Properties")).font(SideFont.secondary).foregroundStyle(Theme.secondaryText)
            metric(L("View Margin"), evidence.margin.map(inspector.insetsText) ?? L("Unavailable"))
            metric(L("View Padding"), evidence.padding.map(inspector.insetsText) ?? L("Unavailable"))
            if let parent = node.parent {
                let parentName = parent.idName.isEmpty ? parent.simpleClassName : "#" + parent.idName
                metric(L("Parent Padding"), evidence.parentPadding.map(inspector.insetsText) ?? L("Unavailable"), parentName)
            }
            if evidence.margin == nil && evidence.padding == nil {
                note(PageInspection.SpacingEvidence.unavailableExplanation)
            }
        }
    }

    // Hierarchy

    private func ancestryCard(_ node: PageInspection.Node) -> some View {
        card("ancestry", L("Hierarchy")) {
            let chain = Array(node.ancestry.suffix(8))
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(chain.enumerated()), id: \.element.id) { offset, item in
                    Button {
                        inspector.selected = item
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.simpleClassName)
                                .foregroundStyle(item === node ? Theme.accent : Theme.text)
                            if !item.idName.isEmpty {
                                Text("#" + item.idName).foregroundStyle(Theme.secondaryText)
                            }
                        }
                        .font(item === node ? SideFont.mono.weight(.semibold) : SideFont.mono)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, CGFloat(offset) * 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Select %@", item.className))
                }
            }
            if !node.children.isEmpty {
                note(L("%@ child views; keep clicking in the screenshot to go deeper", node.children.count))
            }
        }
    }

    // MARK: Sources tab

    @ViewBuilder private var sourcesTab: some View {
        Button(L("Source Search")) { SourceBrowser.shared.show() }
        if !inspector.sourceError.isEmpty { note(inspector.sourceError) }
        if !inspector.sourceCandidates.note.isEmpty { note(inspector.sourceCandidates.note) }
        ForEach(inspector.sourceCandidates.candidates) { candidate in
            Button {
                SourceBrowser.shared.open(path: candidate.hit.path, line: candidate.hit.line)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(inspector.relativePath(candidate.hit.path)):\(candidate.hit.line)")
                        .font(SideFont.mono).foregroundStyle(Theme.accent)
                    Text(candidate.evidence.joined(separator: " · ")).font(SideFont.secondary)
                    Text(candidate.hit.preview).font(SideFont.box).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain)
        }
        if !hasProject {
            note(L("After you choose an Android project in the main window, sources are searched by Activity, Fragment, View ID and text."))
        } else if inspector.sources.isEmpty {
            note(inspector.isSearching ? L("Searching…") : L("Nothing to search for yet; select a view in the screenshot first"))
        }
        ForEach(inspector.sources) { group in
            card("src." + group.term.kind.rawValue + "." + group.term.label,
                 "\(group.term.kind.label) · \(group.term.label)",
                 trailing: { Text("\(group.matches.count)").font(SideFont.secondary).foregroundStyle(Theme.secondaryText) }) {
                if group.matches.isEmpty { note(L("Not found in the project")) }
                if group.truncated { note(L("Results truncated or files skipped; narrow the source roots.")) }
                ForEach(group.matches, id: \.self) { match in
                    Button {
                        SourceBrowser.shared.open(path: match.path, line: match.line)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(inspector.relativePath(match.path)):\(match.line)")
                                .font(SideFont.mono)
                                .foregroundStyle(Theme.accent)
                                .lineLimit(1).truncationMode(.head)
                            Text(match.preview.trimmingCharacters(in: .whitespaces))
                                .font(SideFont.box)
                                .foregroundStyle(Theme.secondaryText)
                                .lineLimit(2).truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Open source preview"))
                    .contextMenu {
                        Button(L("Open Externally")) { NSWorkspace.shared.open(URL(fileURLWithPath: match.path)) }
                        Button(L("Copy Path:Line")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("\(match.path):\(match.line)", forType: .string)
                        }
                        Button(L("Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: match.path)])
                        }
                    }
                }
            }
        }
    }
}
#endif
