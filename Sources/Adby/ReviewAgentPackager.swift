#if os(macOS)
import AppKit
import Foundation
import AdbyCore

/// A design review written into a folder an agent can read plus the pieces to
/// attach to an ACP prompt. The review repository remains the source of truth;
/// the outbox is a disposable copy.
struct PreparedReviewAgentPackage {
    var folder: URL
    var prompt: ReviewAgentPrompt.Package
    var markdownURL: URL
    var jsonURL: URL
    var review: DesignReview.Session
    var isSingleAnnotation: Bool
    /// Deterministic tree oracles copied next to the screenshots, one per page
    /// that was captured with a tree. Empty for legacy pages.
    var treeURLs: [URL]

    var pageCount: Int { review.pages.count }
    var annotationCount: Int { review.annotationCount }
    /// Total inline image bytes; the composer preview shows it.
    var imageBytes: Int { prompt.images.reduce(0) { $0 + $1.png.count } }
}

/// Builds the agent-facing copy of a design review under Application Support.
/// Never writes into the project folder, so exporting for an agent cannot be
/// committed to the repository by accident.
@MainActor
enum ReviewAgentPackager {
    static let outboxRoot = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Adby/AgentOutbox", isDirectory: true)
    /// Keep the newest copies; older ones are disposable.
    static let retainedFolders = 20

    static func prepare(
        session: DesignReview.Session,
        repository: ReviewRepository,
        annotationID: String? = nil,
        options: ReviewAgentPrompt.Options = ReviewAgentPrompt.Options(),
        outbox: URL = outboxRoot
    ) async throws -> PreparedReviewAgentPackage {
        let scoped = annotationID.flatMap { ReviewAgentPrompt.singleAnnotationSession(session, annotationID: $0) } ?? session
        let stamp = timestamp()
        let folder = outbox
            .appendingPathComponent("\(stamp)-\(String(scoped.id.prefix(8)).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let imagesDir = folder.appendingPathComponent("images", isDirectory: true)
        let markdownURL = folder.appendingPathComponent("review.md")
        let jsonURL = folder.appendingPathComponent("review.json")

        let candidates = try await Task.detached(priority: .userInitiated) {
            try ReviewRenderer.writeImages(for: scoped, repository: repository, to: imagesDir)
            let exportOptions = DesignReview.ExportOptions(imageBase: "images", dataPath: "review.json")
            let markdown = DesignReview.markdown(scoped, options: exportOptions)
            try Data(markdown.utf8).write(to: markdownURL, options: .atomic)
            try DesignReview.exportJSON(scoped, options: exportOptions).write(to: jsonURL, options: .atomic)
            var candidates: [ReviewAgentPrompt.ImageCandidate] = []
            for page in scoped.pages {
                for annotation in page.annotations {
                    let name = DesignReview.annotationImageName(annotation.number)
                    guard let data = try? Data(contentsOf: imagesDir.appendingPathComponent(name)) else { continue }
                    candidates.append(.init(number: annotation.number, name: name,
                                             png: data, status: annotation.status))
                }
            }
            return (markdown, candidates, try copyTrees(for: scoped, repository: repository, into: folder))
        }.value

        pruneOutbox(keeping: folder, root: outbox)
        return PreparedReviewAgentPackage(
            folder: folder,
            prompt: ReviewAgentPrompt.package(markdown: candidates.0, candidates: candidates.1, options: options),
            markdownURL: markdownURL,
            jsonURL: jsonURL,
            review: scoped,
            isSingleAnnotation: annotationID != nil,
            treeURLs: candidates.2
        )
    }

    /// Copies each page's tree sidecar verbatim: the file is already a stable,
    /// agent-readable document, so re-encoding it here would risk drift.
    nonisolated static func copyTrees(for session: DesignReview.Session, repository: ReviewRepository,
                          into folder: URL) throws -> [URL] {
        let pages = session.pages.filter { $0.treeFile != nil }
        guard !pages.isEmpty else { return [] }
        let trees = folder.appendingPathComponent("trees", isDirectory: true)
        try FileManager.default.createDirectory(at: trees, withIntermediateDirectories: true)
        var urls: [URL] = []
        for page in pages {
            guard let file = page.treeFile,
                  let data = try? repository.sidecar(file, sessionID: session.id) else { continue }
            let url = trees.appendingPathComponent(SnapshotOracle.fileName(for: page.id))
            try data.write(to: url, options: .atomic)
            urls.append(url)
        }
        return urls
    }

    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// Best effort: removes the oldest folders beyond `retainedFolders`.
    static func pruneOutbox(keeping current: URL, root: URL = outboxRoot) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles) else { return }
        let sorted = entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let excess = sorted.count - retainedFolders
        guard excess > 0 else { return }
        for folder in sorted.prefix(excess) where folder != current {
            try? fm.removeItem(at: folder)
        }
    }
}
#endif
