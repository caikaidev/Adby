#if os(macOS)
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AdbyCore

struct ImageResourceImportView: View {
    let choices: [WorkspaceDirectoryChoice]
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPath: String
    @State private var scanRoot = ""
    @State private var modules: [AndroidResourceModule] = []
    @State private var moduleID = ""
    @State private var directory = "drawable-xhdpi"
    @State private var source: URL?
    @State private var name = ""
    @State private var error: String?
    @State private var imported: URL?
    @State private var loading = true
    @State private var importing = false
    @State private var targeted = false

    init(choices: [WorkspaceDirectoryChoice]) {
        self.choices = choices
        _selectedPath = State(initialValue: choices.first?.path ?? "")
    }

    private var module: AndroidResourceModule? { modules.first { $0.id == moduleID } }
    private var destination: Result<URL, Error>? {
        guard let source, let module else { return nil }
        return Result { try AndroidImageImport.destination(source: source, module: module, directory: directory, name: name) }
    }
    private var canImport: Bool {
        guard !importing, !loading, imported == nil, case .success = destination else { return false }
        return true
    }
    private var selectedChoice: WorkspaceDirectoryChoice? {
        choices.first { $0.path == selectedPath }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Import Image Resource")).font(.title2.bold())
            if choices.count > 1 {
                Picker(L("Import into"), selection: $selectedPath) {
                    ForEach(choices, id: \.id) { choice in
                        Text(choice.title).tag(choice.path)
                    }
                }
                .help(selectedPath)
            }
            Text(scanRoot.isEmpty ? selectedPath : scanRoot)
                .font(.caption).foregroundStyle(Theme.secondaryText)
                .lineLimit(1).truncationMode(.middle)
                .help(selectedPath)
            VStack(spacing: 8) {
                Image(systemName: "photo.badge.plus").font(.largeTitle)
                Text(source?.lastPathComponent ?? L("Drop one image here"))
                Button(L("Choose Image…")) { chooseImage() }
            }
            .frame(maxWidth: .infinity).padding(20)
            .background(targeted ? Theme.accent.opacity(0.15) : Theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .dropDestination(for: URL.self) { urls, _ in
                guard !importing, imported == nil else { return false }
                guard urls.count == 1, let url = urls.first else {
                    error = L("Drop one image at a time.")
                    return false
                }
                select(url)
                return true
            } isTargeted: { targeted = $0 }
            .disabled(importing || imported != nil)
            if loading {
                ProgressView()
            } else if modules.isEmpty {
                Text(L("No Android modules found in this directory.")).foregroundStyle(Theme.secondaryText)
            } else {
                Picker(L("Module"), selection: $moduleID) {
                    ForEach(modules) { Text($0.name).tag($0.id) }
                }
                Picker(L("Resource Directory"), selection: $directory) {
                    ForEach(AndroidImageImport.directories, id: \.self) { Text($0).tag($0) }
                }
                TextField(L("Resource Name (without extension)"), text: $name)
                Text(L("Images are copied unchanged; density selection does not resize them."))
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            if let imported {
                Label(L("Image imported successfully."), systemImage: "checkmark.circle")
                Text(imported.path).font(.caption).textSelection(.enabled)
                Button(L("Reveal in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([imported]) }
            } else if let destination {
                switch destination {
                case .success(let url):
                    Text(url.path).font(.caption).textSelection(.enabled)
                case .failure(let failure):
                    Text(failure.localizedDescription).foregroundStyle(Theme.danger).font(.caption)
                }
            }
            if let error { Text(error).foregroundStyle(Theme.danger).font(.caption) }
            HStack {
                Spacer()
                Button(imported == nil ? L("Cancel") : L("Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(importing)
                if imported == nil {
                    Button(L("Confirm Import")) { performImport() }
                        .keyboardShortcut(.defaultAction).disabled(!canImport)
                }
            }
        }
        .padding(24).frame(width: 540)
        .disabled(importing)
        .interactiveDismissDisabled(importing)
        .task(id: selectedPath) { await loadModules(for: selectedPath) }
        .onChange(of: selectedPath) { _, _ in
            imported = nil
            error = nil
            modules = []
            moduleID = ""
            loading = true
        }
    }

    private func loadModules(for path: String) async {
        guard !path.isEmpty else {
            loading = false
            scanRoot = ""
            return
        }
        loading = true
        let rootPath = AndroidProjectRootLocator.nearest(from: path)
        let root = URL(fileURLWithPath: rootPath, isDirectory: true)
        let found = await Task.detached { AndroidImageImport.modules(projectRoot: root) }.value
        guard !Task.isCancelled, selectedPath == path else { return }
        scanRoot = root.path
        modules = found
        moduleID = found.first?.id ?? ""
        loading = false
    }

    private func select(_ url: URL) {
        source = nil
        error = nil
        guard url.isFileURL, AndroidImageImport.extensions.contains(url.pathExtension.lowercased()) else {
            error = L("Choose a valid PNG, JPEG or WebP image.")
            return
        }
        source = url
        name = AndroidImageImport.suggestedName(for: url)
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .webP]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { select(url) }
    }

    private func performImport() {
        guard canImport, let source, let module else { return }
        importing = true
        error = nil
        let directory = directory, name = name
        Task {
            let result = await Task.detached {
                Result { try AndroidImageImport.importImage(source: source, module: module, directory: directory, name: name) }
            }.value
            importing = false
            switch result {
            case .success(let url): imported = url
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}
#endif
