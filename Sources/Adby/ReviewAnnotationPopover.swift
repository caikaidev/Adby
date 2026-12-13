#if os(macOS)
import AppKit
import SwiftUI

/// Unlike a transient SwiftUI popover, changing apps or Spaces is not an edit commit.
struct ReviewAnnotationPopover: NSViewRepresentable {
    @ObservedObject var inspector: PageInspectorModel
    let anchorRect: CGRect

    final class AnchorView: NSView {
        var windowChanged: (() -> Void)?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(inspector: inspector) }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.windowChanged = { [weak coordinator = context.coordinator, weak view] in
            coordinator?.anchor = view
            coordinator?.refresh()
        }
        context.coordinator.anchor = view
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        context.coordinator.anchor = view
        context.coordinator.anchorRect = anchorRect
        context.coordinator.refresh()
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
        view.windowChanged = nil
        coordinator.disconnect()
    }

    @MainActor
    final class Coordinator: NSObject, NSPopoverDelegate {
        let inspector: PageInspectorModel
        let popover: NSPopover
        weak var anchor: AnchorView?
        var anchorRect = CGRect.zero
        private weak var observedWindow: NSWindow?
        private var windowObservers: [NSObjectProtocol] = []
        private var mouseMonitor: Any?
        private var presentedID: String?
        private var refreshScheduled = false
        private var lifecycleGeneration = 0

        init(inspector: PageInspectorModel, popover: NSPopover? = nil) {
            self.inspector = inspector
            self.popover = popover ?? NSPopover()
            super.init()
            self.popover.behavior = .applicationDefined
            self.popover.animates = false
            self.popover.delegate = self
        }

        func refresh() {
            guard !refreshScheduled else { return }
            refreshScheduled = true
            let generation = lifecycleGeneration
            // Window focus changes trigger SwiftUI tooltip/responder lookups. Never do
            // them inside updateNSView or a synchronous key-window notification.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                self.refreshScheduled = false
                self.updatePresentation()
            }
        }

        private func updatePresentation() {
            observeWindow(anchor?.window)
            guard let draft = inspector.draft, draft.presentation == .popover else {
                popover.close()
                popover.contentViewController = nil
                presentedID = nil
                removeMouseMonitor()
                return
            }
            guard let anchor, let window = anchor.window, window.isVisible, window.isOnActiveSpace else { return }
            if presentedID != draft.id {
                let host = NSHostingController(rootView: AnnotationEditor(inspector: inspector).foregroundStyle(Theme.text))
                host.sizingOptions = [.preferredContentSize]
                popover.contentViewController = host
                presentedID = draft.id
            }
            if popover.isShown {
                if popover.positioningRect != anchorRect { popover.positioningRect = anchorRect }
            } else {
                popover.show(relativeTo: anchorRect, of: anchor, preferredEdge: .maxX)
            }
            if mouseMonitor == nil {
                mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                    self?.handleMouseDown(event)
                    return event
                }
            }
        }

        /// Only deliberate clicks back in this inspector finish an edit.
        func handleMouseDown(_ event: NSEvent) {
            guard let window = anchor?.window, event.window === window,
                  inspector.draft?.presentation == .popover, !inspector.isReviewBusy else { return }
            inspector.dismissDraft(restoringSheetOnFailure: false)
        }

        func popoverShouldClose(_ popover: NSPopover) -> Bool {
            inspector.draft?.presentation != .popover
        }

        private func observeWindow(_ window: NSWindow?) {
            guard observedWindow !== window else { return }
            windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
            windowObservers = []
            observedWindow = window
            guard let window else { return }
            windowObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                })
            windowObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.disconnect()
                    }
                })
        }

        private func removeMouseMonitor() {
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            mouseMonitor = nil
        }

        func disconnect() {
            lifecycleGeneration += 1
            refreshScheduled = false
            removeMouseMonitor()
            windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
            windowObservers = []
            observedWindow = nil
            anchor = nil
            presentedID = nil
            // Dismantling a representable is also a SwiftUI update. Retain the
            // native popover until its focus-changing teardown is safe to run.
            DispatchQueue.main.async { [popover] in
                popover.close()
                popover.contentViewController = nil
            }
        }
    }
}

/// Actual window closure still flushes edits, including sheets without a live screenshot.
/// SwiftUI disappearance also happens during presentation changes and is not a close signal.
struct ReviewInspectorWindowLifecycle: NSViewRepresentable {
    let inspector: PageInspectorModel

    final class ObserverView: NSView {
        weak var inspector: PageInspectorModel?
        private var observer: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.inspector?.cancelInspectorWork()
                        self?.inspector?.dismissDraft()
                    }
                }
        }

        func stopObserving() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.inspector = inspector
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) { view.inspector = inspector }
    static func dismantleNSView(_ view: ObserverView, coordinator: ()) { view.stopObserving() }
}
#endif
