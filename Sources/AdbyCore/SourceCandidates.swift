#if os(macOS)
import Foundation

/// Bounded, project-shared index. Window requests own cancellation, not the
/// completed index. Refreshing the file manifest also invalidates deleted and
/// newly ignored entries. No device collection takes place here.
public final class SourceCandidateIndex: @unchecked Sendable {
    public static let shared = SourceCandidateIndex()
    private struct Entry { let stamp: String; let lines: [ProjectSources.Hit]; let bytes: Int; let incomplete: Bool }
    private var cache: [String: Entry] = [:]
    private let lock = NSLock()
    public init() {}
    public struct Snapshot {
        public var lines: [ProjectSources.Hit]
        public var incomplete: Bool
    }
    public func snapshot(files: [String], cancellation: CommandCancellation) throws -> Snapshot {
        var lines: [ProjectSources.Hit] = []
        var incomplete = false
        var bytes = 0
        for path in files where ["xml", "kt", "java"].contains(URL(fileURLWithPath: path).pathExtension) {
            try ProjectSources.check(cancellation)
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let stamp = "\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0):\(attributes?[.size] ?? 0):\(attributes?[.systemFileNumber] ?? 0)"
            lock.lock(); let cached = cache[path]; lock.unlock()
            let entry: Entry
            if let cached, cached.stamp == stamp { entry = cached }
            else {
                guard let text = try? ProjectSources.load(path, cancellation: cancellation) else { incomplete = true; continue }
                var entries: [ProjectSources.Hit] = []
                var fileIncomplete = false
                for (offset, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    try ProjectSources.check(cancellation)
                    if offset >= 20_000 { fileIncomplete = true; break }
                    // Keep source lines, not full files, with a strict shared budget.
                    entries.append(.init(path: path, line: offset + 1, preview: String(line.prefix(2_048))))
                    if line.count > 2_048 { fileIncomplete = true }
                }
                if path.hasSuffix(".xml") {
                    // Join multiline start tags so include/id attributes need not
                    // share the tag's first line. Keep the original hit location.
                    let tags = try NSRegularExpression(pattern: #"<[^>]{1,65536}>"#)
                    let ns = text as NSString
                    var cursor = 0, line = 1
                    for match in tags.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                        try ProjectSources.check(cancellation)
                        line += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)).filter { $0 == "\n" }.count
                        cursor = match.range.location
                        let tag = ns.substring(with: match.range)
                        if tag.contains("\n") {
                            if tag.count > 2_048 { fileIncomplete = true }
                            entries.append(.init(path: path, line: line, preview: String(tag.prefix(2_048)).replacingOccurrences(of: "\n", with: " ")))
                        }
                    }
                }
                entry = Entry(stamp: stamp, lines: entries, bytes: entries.reduce(0) { $0 + $1.preview.utf8.count + 128 },
                              incomplete: fileIncomplete)
            }
            incomplete = incomplete || entry.incomplete
            bytes += entry.bytes
            if bytes > 16 * 1_024 * 1_024 { incomplete = true; break }
            lines += entry.lines
            lock.lock()
            if cache.values.reduce(0, { $0 + $1.bytes }) + entry.bytes > 16 * 1_024 * 1_024 { cache.removeAll() }
            cache[path] = entry
            lock.unlock()
        }
        try ProjectSources.check(cancellation)
        let active = Set(files)
        lock.lock(); cache = cache.filter { active.contains($0.key) }; lock.unlock()
        return Snapshot(lines: lines, incomplete: incomplete)
    }
}

public enum SourceCandidates {
    public struct Clues: Sendable {
        public var id = ""
        public var text = ""
        public var tag = ""
        public var layout = ""
        public var owners: [String] = []
        public init(id: String = "", text: String = "", tag: String = "", layout: String = "", owners: [String] = []) {
            self.id = id; self.text = text; self.tag = tag; self.layout = layout; self.owners = owners
        }
    }
    public struct Candidate: Identifiable, Sendable {
        public var hit: ProjectSources.Hit
        public var evidence: [String]
        public var id: String { hit.id }
    }
    public struct Result: Sendable {
        public var candidates: [Candidate] = []
        public var truncated = false
        public var note = ""
        public init() {}
    }
    public static func locate(_ clues: Clues, index: SourceCandidateIndex.Snapshot,
                              cancellation: CommandCancellation) throws -> Result {
        var result = Result()
        var hits: [String: Candidate] = [:]
        var layouts = Set<String>()
        var strings = Set<String>()
        let layoutName = URL(fileURLWithPath: clues.layout).deletingPathExtension().lastPathComponent
        func isLayout(_ path: String) -> Bool {
            URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent.hasPrefix("layout")
                && path.hasSuffix(".xml")
        }
        func name(_ path: String) -> String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
        func add(_ hit: ProjectSources.Hit, _ reason: String) {
            if var existing = hits[hit.id] {
                if !existing.evidence.contains(reason) { existing.evidence.append(reason) }
                hits[hit.id] = existing
            } else if hits.count < 300 { hits[hit.id] = Candidate(hit: hit, evidence: [reason]) }
            else { result.truncated = true }
        }
        let stringName = try NSRegularExpression(pattern: #"<string\s+name=["']([^"']+)["']"#)
        var ownerFiles = Set<String>()
        for hit in index.lines {
            try ProjectSources.check(cancellation)
            let line = hit.preview
            if !hit.path.hasSuffix(".xml") && clues.owners.contains(where: { owner in
                let simple = owner.split(separator: ".").last.map(String.init) ?? owner
                return line.range(of: #"\b(class|object)\s+"# + NSRegularExpression.escapedPattern(for: simple) + #"\b"#,
                                  options: .regularExpression) != nil
            }) { ownerFiles.insert(hit.path); add(hit, L("Activity / Fragment class candidate")) }
            if isLayout(hit.path) {
                if !clues.id.isEmpty && (line.contains("@+id/\(clues.id)\"") || line.contains("@id/\(clues.id)\"") ||
                                        line.contains("@+id/\(clues.id)'") || line.contains("@id/\(clues.id)'")) {
                    layouts.insert(name(hit.path)); add(hit, L("XML id declaration"))
                }
                if !clues.layout.isEmpty && name(hit.path) == layoutName && hit.line == 1 {
                    layouts.insert(name(hit.path)); add(hit, L("Device-reported layout name; module / variant not confirmed"))
                }
            }
            if !clues.text.isEmpty && line.contains(clues.text) {
                add(hit, L("Visible text literal candidate"))
                if let match = stringName.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) {
                    strings.insert((line as NSString).substring(with: match.range(at: 1)))
                }
            }
            if !clues.tag.isEmpty && line.contains("\"\(clues.tag)\"") &&
                (line.contains("testTag") || line.contains("tag")) {
                add(hit, L("Available tag literal; not an exact runtime definition"))
            }
        }
        // Reverse include closure retains all modules/variants with the same name.
        var changed = true
        while changed {
            changed = false
            for hit in index.lines where isLayout(hit.path) {
                try ProjectSources.check(cancellation)
                if hit.preview.contains("<include") && layouts.contains(where: {
                    hit.preview.contains("@layout/\($0)\"") || hit.preview.contains("@layout/\($0)'")
                }) {
                    add(hit, L("XML include of a candidate layout"))
                    if layouts.insert(name(hit.path)).inserted { changed = true }
                }
            }
        }
        let code = index.lines.filter { $0.path.hasSuffix(".kt") || $0.path.hasSuffix(".java") }
        var composeFiles = Set<String>()
        for hit in code {
            try ProjectSources.check(cancellation)
            if hit.preview.contains("@Composable") { composeFiles.insert(hit.path) }
            if layouts.contains(where: { hit.preview.range(of: #"\bR\.layout\."# + NSRegularExpression.escapedPattern(for: $0) + #"\b"#, options: .regularExpression) != nil }) {
                add(hit, L("Code reference to a candidate layout"))
            }
            if strings.contains(where: { hit.preview.range(of: #"\bR\.string\."# + NSRegularExpression.escapedPattern(for: $0) + #"\b"#, options: .regularExpression) != nil }) {
                add(hit, L("Resource reference for visible text"))
            }
            if ownerFiles.contains(hit.path) && hit.preview.contains("setContent") {
                add(hit, L("setContent entry in an Activity / Fragment candidate"))
            }
        }
        let matchedFiles = Set(hits.values.map { $0.hit.path })
        for hit in code where composeFiles.contains(hit.path) && matchedFiles.contains(hit.path) {
            try ProjectSources.check(cancellation)
            if hit.preview.contains("fun ") { add(hit, L("Function definition in a Compose candidate file; ownership unconfirmed")) }
        }
        result.candidates = hits.values.sorted {
            $0.hit.path == $1.hit.path ? $0.hit.line < $1.hit.line : $0.hit.path < $1.hit.path
        }
        result.truncated = result.truncated || index.incomplete
        result.note = L("Candidates only: modules and variants remain ambiguous. tools:context alone does not confirm ownership. Compose runtime-to-definition mapping is not available.")
        if clues.tag.isEmpty { result.note += L(" No tag was reported by the current snapshot.") }
        if clues.text.isEmpty && clues.id.isEmpty && clues.layout.isEmpty {
            result.note += L(" No view id, text or device layout clue; exact source cannot be confirmed.")
        }
        if result.truncated { result.note += L(" Index or results truncated; narrow the source roots.") }
        return result
    }
}
#endif
