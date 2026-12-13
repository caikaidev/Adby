#if os(macOS)
import SwiftUI
import AdbyCore

/// The right-hand mirror column: live, controllable video, or in inspect mode
/// the screenshot canvas plus inspector details. The live view stays in the
/// hierarchy while inspecting so the video session never reconnects.
///
/// The column and the diff take turns in the same right-hand region; the
/// strip above the header switches to Changes instead of showing both at once.
struct MirrorPane: View {
    @EnvironmentObject private var model: AdbyModel
    @ObservedObject var session: MirrorSession
    @ObservedObject var inspector: PageInspectorModel
    let frames: WorkspaceFrames
    let onShowChanges: () -> Void

    private var inspecting: Bool { model.isInspecting }

    var body: some View {
        VStack(spacing: 0) {
            if frames.mirror.width >= 260 {
                paneTabs
                Divider()
            }
            if inspecting { InspectorPane.Toolbar(inspector: inspector) } else { liveHeader }
            Divider()
            HStack(spacing: 0) {
                ZStack {
                    MirrorView(session: session, interactive: !inspecting)
                        .padding(12)
                        .opacity(inspecting || !session.hasFrame ? 0 : 1)
                        .allowsHitTesting(!inspecting)
                    if !inspecting && !session.hasFrame { placeholder }
                    if inspecting {
                        ScreenshotCanvas(inspector: inspector)
                            .allowsHitTesting(!inspector.isReviewBusy)
                    }
                }
                .frame(width: max(1, frames.mirrorScreen.width))
                .frame(maxHeight: .infinity)
                .background(Theme.surface)
                if inspecting {
                    InspectorPane.SplitHandle(inspector: inspector, screenWidth: frames.mirrorScreen.width,
                                              inspectorWidth: frames.inspector.width, height: frames.mirror.height)
                    InspectorSidebar(inspector: inspector, hasProject: !model.projectPath.isEmpty, width: frames.inspector.width)
                        .frame(width: max(1, frames.inspector.width))
                        .frame(maxHeight: .infinity)
                }
            }
            if inspecting {
                Divider()
                InspectorPane.StatusBar(inspector: inspector)
            }
        }
        .background(Theme.canvas)
        .modifier(InspectLifecycleIfNeeded(active: inspecting, inspector: inspector))
    }

    private var liveHeader: some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            Text(title).lineLimit(1).truncationMode(.middle).help(title)
            Spacer(minLength: 4)
            Group {
                navButton("chevron.backward", help: L("Back"), keycode: 4)
                navButton("circle", help: L("Home"), keycode: 3)
                navButton("square.on.square", help: L("Recent Apps"), keycode: 187)
            }
            .disabled(!model.isMirrorRunning)
            Divider().frame(height: 16)
            Button { Task { await model.openPageInspector() } } label: {
                Label(L("Inspect"), systemImage: "viewfinder").lineLimit(1)
            }
            .keyboardShortcut("r", modifiers: .command)
            .buttonStyle(.borderless)
            .help(L("Inspect view sizes, colors and source locations of the current page (⌘R)"))
            Button { Task { await model.hideMirrorPane() } } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help(L("Hide Mirror"))
                .accessibilityLabel(L("Hide Mirror"))
        }
        .font(AppFont.callout)
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(Theme.panel)
    }

    /// One-of-N switch for the right-hand region: the diff and the mirror never
    /// share the screen, so this strip is the mirror side of that choice.
    private var paneTabs: some View {
        HStack(spacing: 2) {
            paneTab(L("Changes"), symbol: "arrow.triangle.branch", active: false) { onShowChanges() }
            paneTab(L("Mirror"), symbol: "iphone.gen3", active: true) {}
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(Theme.panel)
    }

    private func paneTab(_ title: String, symbol: String, active: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10))
                Text(title)
            }
            .font(AppFont.caption)
            .foregroundStyle(active ? Theme.accent : Theme.secondaryText)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(active ? Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func navButton(_ symbol: String, help: String, keycode: UInt32) -> some View {
        Button { session.press(keycode: keycode) } label: { Image(systemName: symbol).frame(width: 18, height: 18) }
            .buttonStyle(.borderless)
            .help(help)
            .accessibilityLabel(help)
    }

    private var title: String {
        if !session.deviceName.isEmpty { return session.deviceName }
        return model.selectedSerial.isEmpty ? L("Mirror") : model.selectedSerial
    }

    private var statusColor: Color {
        switch session.state {
        case .running: return Theme.success
        case .launching: return Theme.warning
        case .failed: return Theme.danger
        case .idle: return Theme.idle
        }
    }

    @ViewBuilder private var placeholder: some View {
        VStack(spacing: 10) {
            switch session.state {
            case .launching:
                ProgressView().controlSize(.small)
                Text(L("Starting mirror…")).foregroundStyle(Theme.secondaryText)
            case .running:
                // Some devices only encode a frame when the screen content changes.
                ProgressView().controlSize(.small)
                Text(L("Connected. Waiting for the device screen to change…")).foregroundStyle(Theme.secondaryText)
                Text(L("Touch the device or press Home above to show it."))
                    .font(AppFont.caption).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(Theme.warning)
                Text(message).multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText).textSelection(.enabled)
                Button(L("Try Again")) { model.startMirror() }.disabled(!model.selectedDeviceReady)
            case .idle:
                Image(systemName: "iphone.gen3").font(.system(size: 36)).foregroundStyle(Theme.secondaryText)
                if model.selectedDeviceReady {
                    Text(L("Mirror is stopped")).foregroundStyle(Theme.secondaryText)
                    Button(L("Start Mirror")) { model.startMirror() }
                } else if model.selectedSerial.isEmpty {
                    Text(L("Connect a device to mirror it here")).foregroundStyle(Theme.secondaryText)
                } else {
                    Text(L("Device disconnected, waiting to recover")).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .font(AppFont.callout)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Inspector monitors and caches follow inspect mode, not the always-present column.
private struct InspectLifecycleIfNeeded: ViewModifier {
    let active: Bool
    let inspector: PageInspectorModel

    func body(content: Content) -> some View {
        content.overlay {
            if active { Color.clear.allowsHitTesting(false).modifier(InspectorPane.Lifecycle(inspector: inspector)) }
        }
    }
}
#endif
