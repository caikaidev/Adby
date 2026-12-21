#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// Agent window content: one tab per checkout conversation. The primary
/// checkout's model is the shared session the rest of the app already uses;
/// worktree tabs get their own `ACPConnectionModel` from the store.
struct AgentWindowView: View {
    @EnvironmentObject private var model: AdbyModel
    @EnvironmentObject private var store: AgentSessionStore
    @EnvironmentObject private var language: LanguageSettings

    var body: some View {
        VStack(spacing: 0) {
            if store.entries.count > 1 {
                AgentSessionTabStrip()
                Divider()
            }
            AgentSessionPane()
        }
        .id(language.language)
        .onAppear { syncWithMainProject() }
        .onChange(of: model.projectPath) { _, _ in syncWithMainProject() }
    }

    /// The store tracks the main project (entry identity, worktree cleanup) and
    /// the primary conversation attaches to it, matching the previous window
    /// behavior where the shared model connected on appear and re-attached on
    /// project switches.
    private func syncWithMainProject() {
        store.mainProjectDidChange(model.projectPath)
        store.attachPrimary(projectPath: model.projectPath)
    }
}

/// Mounts the selected checkout's conversation. Rebuilding on tab switches
/// resets per-tab scroll state only; transcript, composer and connection live
/// in the session model.
private struct AgentSessionPane: View {
    @EnvironmentObject private var store: AgentSessionStore

    var body: some View {
        if let model = store.selectedModel {
            ACPConnectionView()
                .environmentObject(model)
                .id(store.selectedID ?? "primary")
        }
    }
}

/// Compact tabs above the conversation, mirroring the terminal's
/// SessionTabStrip. Hidden while only the primary conversation exists.
struct AgentSessionTabStrip: View {
    @EnvironmentObject private var store: AgentSessionStore
    @EnvironmentObject private var terminals: TerminalWorkspace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(store.entries) { entry in
                tab(entry)
            }
            addMenu
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Theme.panel)
    }

    private func tab(_ entry: AgentSessionStore.Entry) -> some View {
        let selected = entry.id == store.selectedID
        let isPrimary = entry.isPrimary
        return Button {
            store.select(entry.checkoutPath)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor(entry.model))
                    .frame(width: 6, height: 6)
                Text(tabTitle(entry))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(selected ? Theme.text : Theme.secondaryText)
            }
            .font(AppFont.caption)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(selected ? Theme.surface : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(entry.checkoutPath)
        .contextMenu {
            Button(L("Close Agent Session")) { store.close(entry.checkoutPath) }
                .disabled(isPrimary || entry.model.isPrompting)
        }
    }

    /// Branch name for linked worktrees, folder name for the primary checkout.
    private func tabTitle(_ entry: AgentSessionStore.Entry) -> String {
        if entry.isPrimary { return entry.displayName }
        return terminals.worktree(for: entry.checkoutPath)?.displayName ?? entry.displayName
    }

    private func statusColor(_ model: ACPConnectionModel) -> Color {
        switch model.status {
        case .connected: return Theme.success
        case .connecting: return Theme.warning
        case .idle: return Theme.idle
        }
    }

    /// Opens a conversation for a worktree that has none yet. The primary
    /// checkout always has its shared session, so the list only offers linked
    /// worktrees.
    private var addMenu: some View {
        Menu {
            if !store.canAdd {
                Text(L("Maximum of %@ agent sessions", store.maximumSessions))
            } else if candidates.isEmpty {
                Text(L("No other worktrees in this repository"))
            } else {
                ForEach(candidates) { worktree in
                    Button(worktree.displayName) { store.open(worktree.path) }
                        .disabled(worktree.path.isEmpty)
                }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                .frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!store.canAdd && !candidates.isEmpty)
        .help(L("Open an agent session for another worktree"))
    }

    private var candidates: [GitWorktree] {
        terminals.worktrees.filter { worktree in
            !worktree.isMain && store.entry(for: worktree.path) == nil
        }
    }
}
#endif
