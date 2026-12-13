import Foundation

/// Which local image resources a view uses, found statically: the attributes of the
/// layout element that declares the view's id, and `R.drawable.x` on code lines that
/// mention the view. The View tree itself does not export drawable resource names.
extension PageInspection {
    public struct DrawableRef: Hashable, Sendable {
        public enum Origin: String, Sendable { case layout, code }
        /// `android:src`, `app:srcCompat`, `android:background`, `app:tint`; `code` for code lines.
        public let attribute: String
        /// As written: `@drawable/ic_search`, `@color/icon_gray`, `?attr/colorPrimary`, `#FF0000`.
        public let value: String
        public let path: String
        public let line: Int
        public let origin: Origin

        /// `drawable` / `mipmap` / `color` for `@type/name` references, else nil.
        public var resourceType: String? { Self.split(value)?.type }
        public var resourceName: String? { Self.split(value)?.name }
        public var isTint: Bool { attribute.lowercased().contains("tint") }

        static func split(_ value: String) -> (type: String, name: String)? {
            guard value.hasPrefix("@"), let slash = value.firstIndex(of: "/") else { return nil }
            var type = String(value[value.index(after: value.startIndex)..<slash])
            if type.hasPrefix("+") { type.removeFirst() }
            if let colon = type.firstIndex(of: ":") { type = String(type[type.index(after: colon)...]) }
            return (type, String(value[value.index(after: slash)...]))
        }
    }

    public struct DrawableFile: Hashable, Sendable {
        public let name: String
        /// `drawable` or `mipmap`.
        public let type: String
        /// Resource folder, e.g. `drawable-xxhdpi`, `drawable-night`, `mipmap-xxxhdpi`.
        public let qualifier: String
        public let path: String
        public var fileExtension: String { URL(fileURLWithPath: path).pathExtension.lowercased() }
        public var isBitmap: Bool { ["png", "webp", "jpg", "jpeg", "gif"].contains(fileExtension) }
    }

    /// Globs listing every drawable and mipmap file (`rg --files`).
    public static let drawableFileGlobs = ["**/res/drawable*/*", "**/res/mipmap*/*"]

    /// Paths, one per line -> resource files. `ic_bg.9.png` is resource `ic_bg`.
    public static func parseDrawableFiles(_ output: String) -> [DrawableFile] {
        drawableFiles(paths: output.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) })
    }

    public static func drawableFiles(paths: [String]) -> [DrawableFile] {
        paths.compactMap { path in
            let url = URL(fileURLWithPath: path)
            let folder = url.deletingLastPathComponent().lastPathComponent
            guard url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "res" else { return nil }
            let type = folder.split(separator: "-").first.map(String.init) ?? folder
            guard type == "drawable" || type == "mipmap" else { return nil }
            let file = url.lastPathComponent
            guard !file.hasPrefix("."), let name = file.split(separator: ".").first.map(String.init), !name.isEmpty else { return nil }
            return DrawableFile(name: name, type: type, qualifier: folder, path: path)
        }
    }

    /// Files of one resource, the best preview first: bitmaps before XML, higher density
    /// first, the default (day) folder before qualified ones.
    public static func sortedDrawableFiles(_ files: [DrawableFile]) -> [DrawableFile] {
        func rank(_ f: DrawableFile) -> (Int, Int, Int, String) {
            let q = f.qualifier.split(separator: "-").dropFirst().map(String.init)
            let densities = ["xxxhdpi", "xxhdpi", "xhdpi", "hdpi", "mdpi", "ldpi", "nodpi", "anydpi"]
            let density = q.lazy.compactMap { densities.firstIndex(of: $0) }.first ?? densities.count
            let others = q.filter { !densities.contains($0) && !$0.hasPrefix("v") }.count
            return (f.isBitmap ? 0 : 1, others, density, f.path)
        }
        return files.sorted { rank($0) < rank($1) }
    }

    /// Whether `preview` is the line declaring `android:id="@+id/<id>"`.
    public static func declaresID(_ preview: String, id: String) -> Bool {
        preview.range(of: #"android:id\s*=\s*"@\+id/"# + escapeRegex(id) + "\"", options: .regularExpression) != nil
    }

    private static let xmlAttribute = try! NSRegularExpression(pattern: #"([A-Za-z_][\w.\-]*:)?([A-Za-z_][\w.\-]*)\s*=\s*"([^"]*)""#)
    private static let codeDrawable = try! NSRegularExpression(pattern: #"\bR\.(drawable|mipmap)\.(\w+)"#)

    /// Image-related attributes of every element in `xml` that declares `@+id/<id>`:
    /// any `@drawable/` or `@mipmap/` value, plus tint attributes (a tinted icon is drawn
    /// in the tint color, not the file's own).
    public static func layoutDrawableRefs(xml: String, path: String, viewID: String) -> [DrawableRef] {
        let ns = xml as NSString
        guard let idPattern = try? NSRegularExpression(pattern: #"android:id\s*=\s*"@\+id/"# + escapeRegex(viewID) + "\"") else { return [] }
        var refs: [DrawableRef] = []
        for idMatch in idPattern.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            let before = ns.range(of: "<", options: .backwards, range: NSRange(location: 0, length: idMatch.range.location))
            guard before.location != NSNotFound else { continue }
            var end = idMatch.range.location
            var inQuote = false
            while end < ns.length {
                let c = ns.character(at: end)
                if c == 34 { inQuote.toggle() } else if c == 62, !inQuote { break }
                end += 1
            }
            let tag = NSRange(location: before.location, length: end - before.location)
            for m in xmlAttribute.matches(in: xml, range: tag) {
                let prefix = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
                let name = ns.substring(with: m.range(at: 2))
                let value = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
                let isImage = value.hasPrefix("@drawable/") || value.hasPrefix("@mipmap/") || value.hasPrefix("@android:drawable/")
                guard isImage || name.lowercased().contains("tint") else { continue }
                let line = ns.substring(to: m.range.location).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                refs.append(DrawableRef(attribute: prefix + name, value: value, path: path, line: line, origin: .layout))
            }
        }
        return refs
    }

    /// `R.drawable.x` / `R.mipmap.x` on one source line, e.g. `binding.ivIcon.setImageResource(R.drawable.ic_add)`.
    public static func codeDrawableRefs(_ match: SourceMatch) -> [DrawableRef] {
        let ns = match.preview as NSString
        return codeDrawable.matches(in: match.preview, range: NSRange(location: 0, length: ns.length)).map {
            DrawableRef(attribute: "code", value: "@\(ns.substring(with: $0.range(at: 1)))/\(ns.substring(with: $0.range(at: 2)))",
                        path: match.path, line: match.line, origin: .code)
        }
    }

    /// Layout files in `matches` that declare the view's id. When the device reports the
    /// view's source layout (Samsung's `semGetSourceLayoutValue()`, e.g. `res/layout/home_top_bar.xml`),
    /// only files with that name are kept if any match.
    public static func layoutDeclarations(of viewID: String, in matches: [SourceMatch], sourceLayout: String?)
        -> (matches: [SourceMatch], confirmed: Bool) {
        let declarations = matches.filter {
            $0.path.hasSuffix(".xml") && $0.path.contains("/res/layout") && declaresID($0.preview, id: viewID)
        }
        if let file = sourceLayout.map({ URL(fileURLWithPath: $0).lastPathComponent }), !file.isEmpty {
            let exact = declarations.filter { URL(fileURLWithPath: $0.path).lastPathComponent == file }
            if !exact.isEmpty { return (exact, true) }
        }
        return (declarations, false)
    }
}

extension PageInspection.Node {
    /// Layout file the view was inflated from, as reported by some ROMs (Samsung One UI):
    /// `res/layout/home_top_bar.xml`.
    public var sourceLayout: String? {
        guard let v = properties["theme:semGetSourceLayoutValue()"], v.hasPrefix("res/") else { return nil }
        return v
    }

    /// ImageView, ImageButton and subclasses such as AppCompatImageView or ShapeableImageView.
    public var isImageView: Bool {
        let name = simpleClassName
        return name.hasSuffix("ImageView") || name.hasSuffix("ImageButton") || name == "ImageView"
    }
}
