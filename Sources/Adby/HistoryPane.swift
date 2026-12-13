#if os(macOS)
import SwiftUI
import AdbyCore

@MainActor
final class HistoryBrowser: ObservableObject {
    @Published var commits: [GitHistory.Commit] = []
    @Published var selected: GitHistory.Commit?
    @Published var base: String?
    @Published var files: [GitHistory.File] = []
    @Published var file: GitHistory.File?
    @Published var preview = GitChanges.Preview()
    @Published var error = ""
    @Published var loading = false
    @Published var limit = 100
    @Published var all = false
    let root: String
    private let queue = LatestWorkQueue()
    init(root: String) { self.root = root }

    private func read<T: Sendable>(_ fetch: @escaping @Sendable (String, CommandCancellation) throws -> T,
                                   apply: @escaping @MainActor (HistoryBrowser, T) -> Void) {
        loading = true
        error = ""
        queue.submit(delay: 0.04) { [weak self, root] token in
            let result = Result { try fetch(root, token) }
            Task { @MainActor in
                guard let self, !token.isCancelled else { return }
                self.loading = false
                switch result {
                case .success(let value): apply(self, value)
                case .failure(let failure): self.error = failure.localizedDescription
                }
            }
        }
    }

    func refresh() {
        let old = selected?.id
        selected = nil
        files = []
        commits = []
        file = nil
        preview = .init()
        read({ [limit, all] in try GitChanges.history(root: $0, limit: limit, all: all, token: $1) }) { browser, list in
            browser.commits = list
            if let current = list.first(where: { $0.id == old }) ?? list.first {
                browser.select(current, relativeTo: current.parents.first)
            }
        }
    }

    func select(_ commit: GitHistory.Commit, relativeTo base: String?) {
        selected = commit
        self.base = base
        files = []
        file = nil
        preview = .init()
        read({ try GitChanges.files(root: $0, commit: commit, base: base, token: $1) }) { browser, files in
            browser.files = files
            if let first = files.first { browser.display(first) }
        }
    }

    func display(_ file: GitHistory.File) {
        guard let selected else { return }
        self.file = file
        preview = .init()
        read({ [base] in try GitChanges.patch(root: $0, commit: selected, base: base, file: file, token: $1) }) {
            $0.preview = $1
        }
    }

    func cancel() { queue.cancel() }
}

struct HistoryPane: View {
    @StateObject private var browser: HistoryBrowser
    let branchFrom: (String) -> Void

    init(root: String, branchFrom: @escaping (String) -> Void) {
        _browser = StateObject(wrappedValue: HistoryBrowser(root: root))
        self.branchFrom = branchFrom
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle(L("All branches"), isOn: $browser.all).toggleStyle(.checkbox)
                Button { browser.refresh() } label: { Image(systemName: "arrow.clockwise") }
                if browser.loading { ProgressView().controlSize(.small) }
                Spacer()
                if let current = browser.selected {
                    Menu {
                        ForEach(current.parents, id: \.self) { id in
                            Button(L("Parent %@", String(id.prefix(9)))) { browser.select(current, relativeTo: id) }
                        }
                        if current.parents.isEmpty {
                            Button(L("Root commit")) { browser.select(current, relativeTo: nil) }
                        }
                        Divider()
                        Text(L("Or right-click a commit to compare"))
                    } label: {
                        Text("\(browser.base.map { String($0.prefix(8)) } ?? "∅") → \(current.id.prefix(8))")
                    }.fixedSize()
                }
            }.padding(8).font(AppFont.caption)
            Divider()
            if !browser.error.isEmpty { Text(browser.error).foregroundStyle(Theme.danger).padding(8) }
            VSplitView {
                HSplitView {
                    List {
                        ForEach(browser.commits) { commit in
                            Button { browser.select(commit, relativeTo: commit.parents.first) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(commit.subject).lineLimit(1)
                                    Text("\(commit.id.prefix(8)) · \(commit.author) · \(commit.date.formatted(date: .numeric, time: .omitted))")
                                        .foregroundStyle(Theme.secondaryText).lineLimit(1)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .listRowBackground(browser.selected?.id == commit.id ? Theme.selection : Color.clear)
                            .contextMenu {
                                Button(L("Copy SHA")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(commit.id, forType: .string)
                                }
                                Button(L("Compare from this commit")) {
                                    if let current = browser.selected { browser.select(current, relativeTo: commit.id) }
                                }.disabled(browser.selected == nil || browser.selected == commit)
                                Button(L("New Worktree…")) { branchFrom(commit.id) }
                            }
                        }
                        if browser.commits.count == browser.limit {
                            Button(L("Load more")) { browser.limit += 100; browser.refresh() }
                        }
                    }.frame(minWidth: 130, idealWidth: 290)
                    List(browser.files) { file in
                        Button { browser.display(file) } label: {
                            HStack {
                                Text(file.status).foregroundStyle(Theme.accent)
                                Text((file.previous.map { $0 + " → " } ?? "") + file.path)
                                    .truncationMode(.middle).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(file.path)
                        .listRowBackground(browser.file == file ? Theme.selection : Color.clear)
                    }.frame(minWidth: 120)
                }.font(AppFont.caption).frame(minHeight: 92, idealHeight: 185)
                GeometryReader { geo in
                    if browser.preview.rows.isEmpty {
                        Text(browser.loading ? L("Loading…") : (browser.preview.notice.isEmpty ? L("No textual changes") : browser.preview.notice))
                            .foregroundStyle(Theme.secondaryText).padding()
                    } else {
                        ScrollView([.horizontal, .vertical]) {
                            ChangesDiffRows(rows: browser.preview.rows, width: max(geo.size.width, 720))
                        }.id((browser.selected?.id ?? "") + (browser.file?.path ?? ""))
                    }
                }.frame(minHeight: 96)
            }
        }
        .onAppear { browser.refresh() }
        .onChange(of: browser.all) { browser.refresh() }
        .onDisappear { browser.cancel() }
    }
}
#endif
