#if os(macOS)
import SwiftUI
import AdbyCore

/// Native surface for a Git hook that asked a question. Output remains a local,
/// read-only transcript; answers are sent to the hook's pseudo terminal.
struct HookReviewSheet: View {
    @ObservedObject var session: HookReviewSession
    @State private var answer = ""
    @FocusState private var answerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            context
            Divider()
            transcript
            if session.truncated {
                Label(L("Earlier output was truncated to keep the panel responsive."),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Theme.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Theme.warning.opacity(0.08))
            }
            Divider()
            footer
        }
        .frame(width: 900, height: 620)
        .tint(Theme.accent)
        .background(Theme.surface)
        .onExitCommand { session.isPresented = false }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: session.purpose == .push ? "arrow.triangle.branch" : "checkmark.seal")
                .foregroundStyle(Theme.accent)
            Text(session.purpose.title).font(.headline)
            if session.isRunning {
                ProgressView().controlSize(.small)
                Text(L("%@s", Int(session.elapsed))).font(.caption).monospacedDigit()
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            Button { session.isPresented = false } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help(L("Hide this panel. The hook keeps running."))
                .accessibilityLabel(L("Hide this panel"))
        }.padding(12)
    }

    private var context: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.detail).font(.system(size: 12, weight: .medium))
            Text(session.repository).font(.caption).foregroundStyle(Theme.secondaryText)
                .lineLimit(1).truncationMode(.head)
            Label(L("Hook output may contain sensitive information; review before sharing."),
                  systemImage: "lock.shield")
                .font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(session.output.isEmpty
                     ? L("Waiting for the hook to produce output…")
                     : session.output)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(session.output.isEmpty ? Theme.secondaryText : Theme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .id("hook-output-end")
            }
            .background(Theme.panel)
            .onChange(of: session.output) { _, _ in
                guard session.isRunning else { return }
                proxy.scrollTo("hook-output-end", anchor: .bottom)
            }
            .onAppear {
                if session.isRunning { proxy.scrollTo("hook-output-end", anchor: .bottom) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var footer: some View {
        if session.isRunning {
            runningFooter
        } else {
            finishedFooter
        }
    }

    private var runningFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.prompt == .credential {
                Label(L("This prompt needs the terminal (password, passphrase or host verification). Stop and complete the operation there."),
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Theme.warning)
                HStack {
                    Spacer()
                    Button(L("Stop")) { session.stop() }
                        .disabled(session.isStopping)
                        .keyboardShortcut(".", modifiers: .command)
                }
            } else {
                if session.answered {
                    Label(L("Answer sent. Use the text field if the hook asks again."),
                          systemImage: "checkmark.bubble")
                        .font(.callout).foregroundStyle(Theme.secondaryText)
                } else if let prompt = session.prompt {
                    Label(prompt == .yesNo ? L("The hook is waiting for Y/N.") : L("The hook is waiting for confirmation."),
                          systemImage: "questionmark.bubble")
                        .font(.callout).foregroundStyle(Theme.accent)
                } else {
                    Label(L("Running… Answer controls unlock after output settles; the text field always accepts input."),
                          systemImage: "hourglass")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                HStack(spacing: 8) {
                    Button { session.allow() } label: {
                        Text(session.purpose.allowTitle)
                            .fontWeight(.semibold)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(session.canAnswer ? Theme.accent : Theme.secondaryText.opacity(0.25))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.canAnswer)
                    .accessibilityIdentifier("git.hook.allow")
                    Button(session.purpose.denyTitle) { session.deny() }
                        .disabled(!session.canAnswer)
                        .accessibilityIdentifier("git.hook.deny")
                    TextField(L("Other answer"), text: $answer)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .focused($answerFocused)
                        .disabled(session.isStopping)
                        .onSubmit { session.sendCustom(answer); answer = "" }
                        .help(L("Type any answer the hook asks for and press Return."))
                        .accessibilityIdentifier("git.hook.answer")
                    if !answer.isEmpty {
                        Button(L("Send")) { session.sendCustom(answer); answer = "" }
                    }
                    if let last = session.lastAnswer {
                        Text(L("Sent: %@", last)).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Button(L("Stop")) { session.stop() }
                        .disabled(session.isStopping)
                        .keyboardShortcut(".", modifiers: .command)
                        .accessibilityIdentifier("git.hook.stop")
                }
            }
        }
        .padding(12)
        .background(Theme.surface)
    }

    private var finishedFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.wasTimedOut {
                Label(L("Stopped after the interactive timeout. The remote may already have received part of the operation; inspect it before retrying."),
                      systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(Theme.warning)
            } else if session.wasStopped {
                Label(L("Stopped. The remote may already have received part of the operation; inspect it before retrying."),
                      systemImage: "stop.circle")
                    .foregroundStyle(Theme.warning)
            } else if session.succeeded {
                Label(session.purpose.succeededTitle, systemImage: "checkmark.circle")
                    .foregroundStyle(Theme.success)
            } else if session.wasDeclined {
                Label(session.purpose == .push ? L("Push declined by the Y/N answer.") : L("Commit declined by the Y/N answer."),
                      systemImage: "hand.raised")
                    .foregroundStyle(Theme.secondaryText)
            } else {
                Label(session.result?.output.split(separator: "\n").first.map(String.init) ?? L("Failed"),
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.danger)
                    .lineLimit(2)
            }
            HStack {
                Spacer()
                Button(L("Done")) { session.isPresented = false }
            }
        }
        .padding(12)
        .background(Theme.surface)
    }
}
#endif
