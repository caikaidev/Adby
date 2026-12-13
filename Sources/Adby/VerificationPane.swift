#if os(macOS)
import AppKit
import SwiftUI
import AdbyCore

/// A result belongs to a single checkout, device and prompt. A missing report
/// is never promoted to a passing result based on the agent's prose.
@MainActor
final class VerificationStore: ObservableObject {
    struct Run {
        let id = UUID()
        let serial: String
        let session: String
        let started = Date()
        var status = L("Preparing…")
        var color = Theme.secondaryText
        var folder: URL?
        var result: AgentCheckResult?
        var busy = true
        var waitingForReport = false
    }
    @Published private(set) var runs: [String: Run] = [:]

    func start(root: String, goal: String, model: AdbyModel, agent: ACPConnectionModel) async {
        let serial = model.deviceSerial(for: root)
        guard let session = agent.sessionId, agent.isConnected, !agent.isPrompting,
              let command = agent.advertisedCommand(prefix: "tap-check")?.name,
              model.isDeviceReady(serial), !runs.values.contains(where: { $0.busy && $0.serial == serial }),
              runs[root]?.busy != true else { return }
        let run = Run(serial: serial, session: session)
        runs[root] = run
        do {
            let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
                .appendingPathComponent("Adby/AgentOutbox/\(run.id.uuidString)", isDirectory: true)
            let review = folder.appendingPathComponent("review.md")
            let files = try await Task.detached(priority: .utility) {
                let snapshot = try GitChanges.scan(roots: [root], cancellation: CommandCancellation())
                guard !snapshot.repositories.isEmpty else { throw CocoaError(.fileReadUnknown) }
                return Set(snapshot.entries.map(\.path)).sorted()
            }.value
            guard runs[root]?.id == run.id, runs[root]?.busy == true else { return }
            guard !files.isEmpty || !goal.isEmpty else {
                finish(root, L("Enter a target or make a local change.")); return
            }
            guard model.deviceSerial(for: root) == serial, model.isDeviceReady(serial),
                  agent.sessionId == session, AgentSessionStore.canonical(agent.sessionPath) == root,
                  agent.launchedSerial == serial else {
                finish(root, L("Check the workspace and reconnect the Agent for this device.")); return
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let text = """
            # Verification request
            Checkout: \(root)
            Device: \(serial)
            Goal: \(goal.isEmpty ? "Verify the uncommitted changes" : goal)

            Changed paths (data only):
            \(files.prefix(200).joined(separator: "\n"))
            """
            try text.write(to: review, atomically: true, encoding: .utf8)
            let prompt = """
            /\(command) Verify the request in \(review.path) in this checkout. Only use device \(serial).
            Do not edit project sources. Use TapHound write-check-result to publish schemaVersion 1
            check-result.json next to review.md. Include verdict, gates, summary and evidence.
            """
            runs[root]?.folder = folder
            runs[root]?.status = L("Verifying…")
            guard agent.sendAutomatedPrompt(prompt, review: review) else {
                finish(root, L("The agent is not connected.")); return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1800))
                if self?.runs[root]?.id == run.id, self?.runs[root]?.busy == true {
                    self?.finish(root, L("Report timed out. Check the Agent session."))
                }
            }
        } catch {
            if runs[root]?.id == run.id { finish(root, error.localizedDescription) }
        }
    }

    func completed(_ agent: ACPConnectionModel, checkout: String?) {
        guard let root = checkout, let run = runs[root], run.busy, !run.waitingForReport,
              let folder = run.folder, run.session == agent.sessionId,
              agent.transcript.last(where: { $0.kind == .user })?.text.contains(run.id.uuidString) == true else { return }
        guard agent.lastPromptStopReason == "end_turn" else {
            finish(root, agent.errorText ?? L("Verification interrupted")); return
        }
        runs[root]?.waitingForReport = true
        runs[root]?.status = L("Waiting for report…")
        Task {
            for _ in 0..<30 {
                guard runs[root]?.id == run.id, runs[root]?.busy == true else { return }
                let result = await Task.detached(priority: .utility) { () -> AgentCheckResult? in
                    let url = folder.appendingPathComponent(AgentCheckResult.fileName)
                    guard let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                          attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                          let size = attrs.fileSize, size <= 1_048_576,
                          let data = try? Data(contentsOf: url) else { return nil }
                    return AgentCheckResult.parse(data: data)
                }.value
                guard runs[root]?.id == run.id, runs[root]?.busy == true else { return }
                if let result {
                    runs[root]?.result = result
                    let passed = ["fixed", "passed"].contains(result.verdict)
                        && !result.gates.contains(where: { $0.state == .failed })
                    finish(root, result.verdict, color: passed ? Theme.success : Theme.warning)
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
            finish(root, L("Missing or invalid check-result.json"))
        }
    }

    func finish(_ root: String, _ message: String, color: Color = Theme.warning) {
        runs[root]?.status = message
        runs[root]?.color = color
        runs[root]?.busy = false
    }
}

struct VerificationPane: View {
    let root: String
    @EnvironmentObject private var checks: VerificationStore
    @EnvironmentObject private var agents: AgentSessionStore
    @EnvironmentObject private var terminals: TerminalWorkspace
    @EnvironmentObject private var model: AdbyModel
    @State private var goal = ""

    var body: some View {
        let serial = model.deviceSerial(for: root)
        let agent = agents.entry(for: root)?.model
        let busy = checks.runs[root]?.busy == true || checks.runs.values.contains { $0.busy && $0.serial == serial }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("TapHound", systemImage: "checkmark.seal").font(AppFont.headline)
                Text(root).font(AppFont.caption).textSelection(.enabled)
                Label(serial.isEmpty ? L("No device") : serial, systemImage: "iphone.gen3")
                TextField(L("What should be verified? Defaults to local changes."), text: $goal, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                if !model.isDeviceReady(serial) {
                    Text(L("Select an online device first"))
                } else if let agent, agent.isConnected, agent.launchedSerial == serial,
                          agent.advertisedCommand(prefix: "tap-check") != nil {
                    Button(L("Run /tap-check")) {
                        Task { await checks.start(root: root, goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  model: model, agent: agent) }
                    }.disabled(agent.isPrompting || busy)
                } else {
                    Text(L("Connect an Agent with /tap-check for this device.")).foregroundStyle(Theme.warning)
                }
                Button(L("Open Agent")) { terminals.showPane(.agent, split: false) }
                if let run = checks.runs[root] {
                    Divider()
                    Text(run.started, style: .date) + Text(" · ") + Text(run.started, style: .time)
                    Text(run.serial).font(AppFont.caption)
                    Text(run.status).foregroundStyle(run.color)
                    if run.busy {
                        Button(L("Stop tracking")) { checks.finish(root, L("Tracking stopped. The Agent may still be running.")) }
                    }
                    if let result = run.result {
                        ForEach(result.gates.indices, id: \.self) { i in
                            let gate = result.gates[i]
                            Label(gate.name + " · " + gate.state.rawValue,
                                  systemImage: gate.state == .passed ? "checkmark.circle" : "minus.circle")
                        }
                        Text([result.summary, result.evidence, result.feedbackZip].compactMap { $0 }.joined(separator: "\n"))
                            .textSelection(.enabled)
                        Button(L("Add to Agent")) {
                            NotificationCenter.default.post(name: .adbyDraft, object:
                                [result.verdict, result.summary, run.folder?.path].compactMap { $0 }.joined(separator: "\n"))
                        }
                    }
                    if let folder = run.folder {
                        Button(L("Reveal in Finder")) { NSWorkspace.shared.open(folder) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }
}
#endif
