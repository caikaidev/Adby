#if os(macOS)
import Foundation
import AdbyCore

struct ReviewSummary: Identifiable, Equatable, Sendable {
    let id: String
    let project: String
    let projectID: String?
    let displayTitle: String
    let annotationCount: Int
    let hasContent: Bool
    let updatedAt: Date

    init(_ session: DesignReview.Session) {
        id = session.id; project = session.project; projectID = session.projectID
        displayTitle = session.displayTitle; annotationCount = session.annotationCount
        hasContent = !session.pages.isEmpty || !session.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        updatedAt = session.updatedAt
    }
}

/// Synchronous disk operations run only on the repository actor, never the main actor.
struct ReviewDiskStore: Sendable {
    let root: URL
    var beforeWrite: @Sendable (URL) throws -> Void = { _ in }

    func folder(_ id: String) throws -> URL {
        try child(id, in: root)
    }

    func child(_ name: String, in parent: URL) throws -> URL {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\") else {
            throw ReviewRepository.Failure.invalidPath
        }
        let url = parent.appendingPathComponent(name)
        guard url.resolvingSymlinksInPath().deletingLastPathComponent().path == parent.resolvingSymlinksInPath().path else {
            throw ReviewRepository.Failure.invalidPath
        }
        return url
    }

    func list() throws -> [DesignReview.Session] {
        try scan { $0 }.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }

    func summaries() throws -> [ReviewSummary] {
        try scan { ReviewSummary($0) }.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }

    func load(_ id: String) throws -> DesignReview.Session {
        let session = try DesignReview.decodeSession(Data(contentsOf: child("session.json", in: folder(id))))
        guard session.id == id else { throw ReviewRepository.Failure.invalidPath }
        return session
    }

    private func scan<T>(_ transform: (DesignReview.Session) -> T) throws -> [T] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                           options: .skipsHiddenFiles).filter {
            try $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        }.map { directory in
            try autoreleasepool { transform(try load(directory.lastPathComponent)) }
        }
    }

    func save(_ session: DesignReview.Session, images: [String: Data]) throws {
        let directory = try folder(session.id)
        let isNew = !FileManager.default.fileExists(atPath: directory.path)
        let staging = isNew ? root.appendingPathComponent(".staging-" + UUID().uuidString) : directory
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { if isNew { try? FileManager.default.removeItem(at: staging) } }
        for (name, bytes) in images {
            let url = try child(name, in: staging)
            if FileManager.default.fileExists(atPath: url.path) {
                guard try Data(contentsOf: url) == bytes else { throw ReviewRepository.Failure.imageConflict }
            } else {
                try beforeWrite(child(name, in: directory))
                try bytes.write(to: url, options: .atomic)
            }
        }
        // Images precede the manifest. A failed manifest leaves only unreferenced assets.
        try beforeWrite(child("session.json", in: directory))
        try DesignReview.encoder().encode(session).write(to: child("session.json", in: staging), options: .atomic)
        if isNew { try FileManager.default.moveItem(at: staging, to: directory) }
    }

    func delete(_ id: String) throws {
        let directory = try folder(id)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try beforeWrite(directory)
        // Rename is the commit point. A crash during cleanup cannot resurrect the session.
        let trash = root.appendingPathComponent(".deleted-" + UUID().uuidString)
        try FileManager.default.moveItem(at: directory, to: trash)
        try? FileManager.default.removeItem(at: trash)
    }

    func projects() throws -> [ReviewProject] {
        let url = try child("projects.json", in: root)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([ReviewProject].self, from: Data(contentsOf: url))
    }

    func saveProjects(_ projects: [ReviewProject]) throws {
        let url = try child("projects.json", in: root)
        try beforeWrite(url)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(projects).write(to: url, options: .atomic)
    }
}

actor ReviewRepository {
    enum Failure: Error, LocalizedError {
        case invalidPath, imageConflict, missingSession, missingPage, staleSnapshot, wrongProject, nothingToUndo
        var errorDescription: String? {
            switch self {
            case .invalidPath: return L("Invalid design review storage path")
            case .imageConflict: return L("The saved screenshot cannot be overwritten")
            case .missingSession: return L("The design review is no longer available")
            case .missingPage: return L("The design review page is no longer available")
            case .staleSnapshot: return L("The design review changed; retry using the current version")
            case .wrongProject: return L("This design review belongs to a different project")
            case .nothingToUndo: return L("There is no annotation change to undo")
            }
        }
    }

    enum Change: Sendable {
        case title(String)
        case fixCheckout(String?)
        case addPage(DesignReview.Page, Data)
        case annotation(DesignReview.Annotation, pageID: String, newPage: DesignReview.Page?, image: Data?)
        case deleteAnnotation(String)
        case moveAnnotation(String, Int)
        case removePage(String)
        case sources(pageID: String, page: [DesignReview.SourceHit], fragments: [String],
                     annotationID: String?, annotation: [DesignReview.SourceHit])
        case fragments(pageID: String, details: [DesignReview.Fragment],
                       owners: [String: String], otherOwners: [String: String])
        case undo
    }

    private enum Undo {
        case remove(String)
        case restore(DesignReview.Annotation, pageID: String, index: Int)
    }
    private struct Entry {
        var session: DesignReview.Session
        var generation: UInt64 = 0
        var undo: [Undo] = []
        var snapshot: ReviewWorkspaceSnapshot {
            .init(session: session, generation: generation, canUndo: !undo.isEmpty)
        }
    }
    nonisolated let root: URL
    private let disk: ReviewDiskStore
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> String
    private var entries: [String: Entry] = [:]
    private var recency: [String] = []
    private var pinned: Set<String> = []
    private var generationCounter: UInt64 = 0
    static let maximumCachedSessions = 8
    var cachedSessionCount: Int { entries.count }

    private func nextGeneration() -> UInt64 {
        generationCounter += 1
        return generationCounter
    }

    private func cache(_ entry: Entry) {
        let id = entry.session.id
        entries[id] = entry
        recency.removeAll { $0 == id }
        recency.append(id)
        while entries.count > Self.maximumCachedSessions,
              let oldest = recency.first(where: { !pinned.contains($0) && $0 != id }) {
            entries.removeValue(forKey: oldest)
            recency.removeAll { $0 == oldest }
        }
    }

    init(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Adby/Reviews", isDirectory: true),
         now: @escaping @Sendable () -> Date = { Date() },
         makeID: @escaping @Sendable () -> String = { UUID().uuidString },
         beforeWrite: @escaping @Sendable (URL) throws -> Void = { _ in }) {
        self.root = root
        self.disk = ReviewDiskStore(root: root, beforeWrite: beforeWrite)
        self.now = now; self.makeID = makeID
    }

    /// No suspension between validation, disk commit and state update: no actor reentrancy.
    func openProject(_ path: String, createNew: Bool = false) throws -> ReviewWorkspaceSnapshot {
        let path = ReviewProject.normalizedPath(path)
        let sessions = try disk.summaries() // Fail closed without retaining every full document.
        let project = try registerProject(path)
        if !createNew, let summary = sessions.first(where: { belongs($0, to: project, path: path) }) {
            var session = try disk.load(summary.id)
            if var cached = entries[session.id] {
                cached.session.project = path
                cached.session.projectID = project?.id
                cache(cached)
                return cached.snapshot
            }
            session.project = path
            session.projectID = project?.id
            let entry = Entry(session: session, generation: nextGeneration())
            cache(entry)
            return entry.snapshot
        }
        return try makeDraft(path: path, project: project, persist: true)
    }

    /// Inspector launches keep blank reviews in memory until a title or page is saved.
    func startDraft(projectPath: String) throws -> ReviewWorkspaceSnapshot {
        let path = ReviewProject.normalizedPath(projectPath)
        return try makeDraft(path: path, project: registerProject(path), persist: false)
    }

    private func makeDraft(path: String, project: ReviewProject?, persist: Bool) throws -> ReviewWorkspaceSnapshot {
        let session = DesignReview.Session(id: makeID(), project: path, device: "",
                                           createdAt: now(), projectID: project?.id)
        if persist { try disk.save(session, images: [:]) }
        let entry = Entry(session: session, generation: nextGeneration())
        cache(entry)
        return entry.snapshot
    }

    func list(projectPath: String) throws -> [DesignReview.Session] {
        try summaries(projectPath: projectPath).map { try disk.load($0.id) }
    }

    func summaries(projectPath: String) throws -> [ReviewSummary] {
        let path = ReviewProject.normalizedPath(projectPath)
        let project = try disk.projects().first { $0.path == path }
        return try disk.summaries().filter { belongs($0, to: project, path: path) }
    }

    func open(_ id: String, projectPath: String) throws -> ReviewWorkspaceSnapshot {
        guard try summaries(projectPath: projectPath).contains(where: { $0.id == id }) else {
            throw Failure.wrongProject
        }
        var session = try disk.load(id)
        session.project = ReviewProject.normalizedPath(projectPath)
        session.projectID = try disk.projects().first(where: { $0.path == session.project })?.id
        if var entry = entries[id] {
            entry.session.project = session.project
            entry.session.projectID = session.projectID
            cache(entry)
            return entry.snapshot
        }
        let entry = Entry(session: session, generation: nextGeneration())
        cache(entry)
        return entry.snapshot
    }

    func apply(_ change: Change, to id: String, generation: UInt64) throws -> ReviewWorkspaceSnapshot {
        guard var entry = entries[id] else { throw Failure.missingSession }
        guard entry.generation == generation else { throw Failure.staleSnapshot }
        var images: [String: Data] = [:]
        switch change {
        case .title(let title): entry.session.title = title
        case .fixCheckout(let path): entry.session.fixCheckoutPath = path
        case .addPage(let page, let data):
            guard !entry.session.pages.contains(where: { $0.id == page.id }) else { throw Failure.imageConflict }
            entry.session.pages.append(page)
            images[page.screenshot] = data
        case .annotation(let annotation, let pageID, let page, let image):
            var annotation = annotation
            if let page, let image {
                guard page.id == pageID, !entry.session.pages.contains(where: { $0.id == pageID }) else {
                    throw Failure.imageConflict
                }
                entry.session.pages.append(page)
                images[page.screenshot] = image
            }
            if entry.session.annotation(annotation.id) != nil {
                guard entry.session.indexPath(of: annotation.id).map({ entry.session.pages[$0.page].id }) == pageID else {
                    throw Failure.missingPage
                }
                // An editor opened before source lookup finished must not erase that evidence.
                if annotation.target.locator?.sources.isEmpty == true,
                   let sources = entry.session.annotation(annotation.id)?.target.locator?.sources {
                    annotation.target.locator?.sources = sources
                }
                if annotation.target.locator?.fragment == nil {
                    annotation.target.locator?.fragment = entry.session.annotation(annotation.id)?.target.locator?.fragment
                }
                if annotation.target.other?.fragment == nil {
                    annotation.target.other?.fragment = entry.session.annotation(annotation.id)?.target.other?.fragment
                }
                entry.session.update(annotation)
            } else {
                guard entry.session.add(annotation, toPage: pageID) else { throw Failure.missingPage }
                entry.undo.append(.remove(annotation.id))
            }
        case .deleteAnnotation(let annotationID):
            guard let at = entry.session.indexPath(of: annotationID) else { return entry.snapshot }
            entry.undo.append(.restore(entry.session.pages[at.page].annotations[at.item],
                                       pageID: entry.session.pages[at.page].id, index: at.item))
            entry.session.remove(annotationID)
        case .moveAnnotation(let annotationID, let offset): entry.session.move(annotationID, by: offset)
        case .removePage(let pageID):
            entry.session.removePage(pageID)
            entry.undo.removeAll()
            // Unreferenced screenshots remain until session deletion; failed writes never lose evidence.
        case .sources(let pageID, let hits, let fragments, let annotationID, let annotationHits):
            guard let index = entry.session.pages.firstIndex(where: { $0.id == pageID }) else { return entry.snapshot }
            if !hits.isEmpty {
                entry.session.pages[index].sources = hits
            }
            if entry.session.pages[index].fragmentDetails == nil, !fragments.isEmpty {
                entry.session.pages[index].fragments = fragments
            }
            if let annotationID, var annotation = entry.session.annotation(annotationID),
               annotation.target.locator?.sources.isEmpty == true, !annotationHits.isEmpty {
                annotation.target.locator?.sources = annotationHits
                entry.session.update(annotation)
            }
        case .fragments(let pageID, let details, let owners, let otherOwners):
            guard let index = entry.session.pages.firstIndex(where: { $0.id == pageID }) else { return entry.snapshot }
            entry.session.pages[index].fragments = details.map(\.name)
            entry.session.pages[index].fragmentDetails = details
            for item in entry.session.pages[index].annotations.indices {
                let id = entry.session.pages[index].annotations[item].id
                if let owner = owners[id] { entry.session.pages[index].annotations[item].target.locator?.fragment = owner }
                if let owner = otherOwners[id] { entry.session.pages[index].annotations[item].target.other?.fragment = owner }
            }
        case .undo:
            guard let undo = entry.undo.popLast() else { throw Failure.nothingToUndo }
            switch undo {
            case .remove(let annotationID): entry.session.remove(annotationID)
            case .restore(let annotation, let pageID, let index):
                guard let page = entry.session.pages.firstIndex(where: { $0.id == pageID }) else { throw Failure.missingPage }
                entry.session.pages[page].annotations.insert(annotation, at: min(index, entry.session.pages[page].annotations.count))
                entry.session.renumber()
            }
        }
        if entry.session.device.isEmpty {
            entry.session.device = entry.session.pages.first?.capture?.deviceSerial ?? ""
        }
        guard entry.session != entries[id]?.session else { return entry.snapshot }
        entry.session.updatedAt = now()
        try disk.save(entry.session, images: images)
        entry.generation = nextGeneration()
        // Bound undo metadata. Images are already on disk, not copied into each undo record.
        entry.undo = Array(entry.undo.suffix(100))
        cache(entry)
        return entry.snapshot
    }

    func delete(_ id: String, generation: UInt64) throws {
        guard let entry = entries[id], entry.generation == generation else { throw Failure.staleSnapshot }
        try disk.delete(id)
        entries.removeValue(forKey: id)
        recency.removeAll { $0 == id }
    }

    func deleteAndOpen(_ id: String, generation: UInt64, projectPath: String) throws -> ReviewWorkspaceSnapshot {
        guard let entry = entries[id], entry.generation == generation else { throw Failure.staleSnapshot }
        pinned.insert(id)
        defer { pinned.remove(id) }
        let others = try summaries(projectPath: projectPath).filter { $0.id != id }
        let replacement: ReviewWorkspaceSnapshot
        if let next = others.first {
            replacement = try open(next.id, projectPath: projectPath)
        } else {
            replacement = try openProject(projectPath, createNew: true)
        }
        do {
            try delete(id, generation: generation)
        } catch {
            if others.isEmpty {
                // The replacement is ours and has no user edits; don't publish it on failure.
                try? delete(replacement.session.id, generation: replacement.generation)
            }
            throw error
        }
        return replacement
    }

    /// Explicit user-approved relocation only; never infer identity from a folder name.
    func relocate(_ id: String, generation: UInt64, to newPath: String) throws -> ReviewWorkspaceSnapshot {
        guard var entry = entries[id], entry.generation == generation,
              let projectID = entry.session.projectID else { throw Failure.staleSnapshot }
        let path = ReviewProject.normalizedPath(newPath)
        var projects = try disk.projects()
        guard !path.isEmpty, let index = projects.firstIndex(where: { $0.id == projectID }),
              !projects.contains(where: { $0.id != projectID && $0.path == path }) else { throw Failure.wrongProject }
        let oldPath = projects[index].path
        // Upgrade explicitly associated legacy sessions before moving the registry pointer.
        // If a write fails, the old registry remains usable with the same stable ID.
        for var session in try disk.list() where session.projectID == nil && ReviewProject.normalizedPath(session.project) == oldPath {
            session.projectID = projectID
            try disk.save(session, images: [:])
        }
        projects[index].path = path
        try disk.saveProjects(projects)
        entry.session.project = path
        entry.generation = nextGeneration()
        cache(entry)
        return entry.snapshot
    }

    nonisolated func folder(_ id: String) throws -> URL { try disk.folder(id) }
    nonisolated func imageURL(sessionID: String, file: String) throws -> URL {
        try disk.child(file, in: disk.folder(sessionID))
    }

    /// Sidecars (tree oracles, exported evidence) live next to the screenshots.
    /// Writing them is best effort: a page stays usable without one.
    nonisolated func writeSidecar(_ data: Data, name: String, sessionID: String) throws {
        try data.write(to: try imageURL(sessionID: sessionID, file: name), options: .atomic)
    }

    nonisolated func sidecar(_ name: String, sessionID: String) throws -> Data {
        try Data(contentsOf: try imageURL(sessionID: sessionID, file: name))
    }

    private func registerProject(_ path: String) throws -> ReviewProject? {
        guard !path.isEmpty else { return nil }
        var projects = try disk.projects()
        if let project = projects.first(where: { $0.path == path }) { return project }
        let project = ReviewProject(id: makeID(), path: path)
        projects.append(project)
        try disk.saveProjects(projects)
        return project
    }

    private func belongs(_ session: ReviewSummary, to project: ReviewProject?, path: String) -> Bool {
        if let id = session.projectID { return project?.id == id }
        return ReviewProject.normalizedPath(session.project) == path
    }
}
#endif
