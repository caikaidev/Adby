import Foundation
import ImageIO

public struct AndroidResourceModule: Identifiable, Hashable, Sendable {
    public let directory: URL
    public let name: String
    public var id: String { directory.path }
    public var resourceDirectory: URL { directory.appendingPathComponent("src/main/res") }
}

/// Filesystem discovery deliberately does not execute untrusted Gradle scripts.
public enum AndroidImageImport {
    public static let directories = ["drawable", "drawable-ldpi", "drawable-mdpi", "drawable-hdpi",
                                     "drawable-xhdpi", "drawable-xxhdpi", "drawable-xxxhdpi", "drawable-nodpi"]
    public static let extensions = ["png", "jpg", "jpeg", "webp"]

    public static func modules(projectRoot: URL) -> [AndroidResourceModule] {
        let fm = FileManager.default
        let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath()
        let excluded: Set<String> = ["build", "gradle", "node_modules", "buildSrc", "src"]
        var result: [AndroidResourceModule] = []
        func inspect(_ directory: URL) {
            let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
            let scripts = ["build.gradle.kts", "build.gradle"].compactMap {
                try? String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8)
            }
            guard !scripts.isEmpty else { return }
            let hasSources = fm.fileExists(atPath: directory.appendingPathComponent("src/main/AndroidManifest.xml").path)
                || fm.fileExists(atPath: directory.appendingPathComponent("src/main/res").path)
            let appliesAndroid = scripts.contains { script in
                let uncommented = script
                    .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"(?m)//.*$"#, with: "", options: .regularExpression)
                let pattern = #"(?:\bid\s*\(?\s*["']com\.android\.(?:application|library|dynamic-feature)["']\s*\)?|\bapply\s+plugin:\s*["']com\.android\.(?:application|library|dynamic-feature)["'])"#
                let regex = try! NSRegularExpression(pattern: pattern)
                let text = uncommented as NSString
                return regex.matches(in: uncommented, range: NSRange(location: 0, length: text.length)).contains { match in
                    let suffix = text.substring(from: NSMaxRange(match.range))
                        .components(separatedBy: .newlines).first ?? ""
                    return !(suffix.components(separatedBy: "}").first ?? "").contains("apply false")
                }
            }
            guard hasSources || appliesAndroid else { return }
            let relative = directory == root ? ":" : ":" + directory.path.dropFirst(root.path.count + 1).replacingOccurrences(of: "/", with: ":")
            result.append(AndroidResourceModule(directory: directory, name: relative))
        }
        inspect(root)
        if let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                      options: [.skipsHiddenFiles]) {
            for case let url as URL in walker {
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { continue }
                if values.isSymbolicLink == true || excluded.contains(url.lastPathComponent) {
                    walker.skipDescendants()
                    continue
                }
                if values.isDirectory == true { inspect(url) }
            }
        }
        return result.sorted { a, b in
            if (a.name == ":app") != (b.name == ":app") { return a.name == ":app" }
            return a.name < b.name
        }
    }

    public static func suggestedName(for source: URL) -> String {
        let stem = resourceName(source.lastPathComponent)
        var name = stem.lowercased().replacingOccurrences(of: "[^a-z0-9_]", with: "_", options: .regularExpression)
        if name.isEmpty { name = "image" }
        if name.first?.isNumber == true { name = "image_" + name }
        return name
    }

    private static func resourceName(_ filename: String) -> String {
        let stem = (filename as NSString).deletingPathExtension
        return stem.hasSuffix(".9") ? String(stem.dropLast(2)) : stem
    }

    public static func destination(source: URL, module: AndroidResourceModule,
                                   directory: String, name: String) throws -> URL {
        guard directories.contains(directory),
              name.range(of: "^[a-z_][a-z0-9_]*$", options: .regularExpression) != nil else {
            throw ImportError.invalidName
        }
        guard extensions.contains(source.pathExtension.lowercased()) else { throw ImportError.invalidImage }
        let suffix = source.lastPathComponent.lowercased().hasSuffix(".9.png") ? ".9.png" : "." + source.pathExtension.lowercased()
        let target = module.resourceDirectory.appendingPathComponent(directory).appendingPathComponent(name + suffix)
        // Resolving a nonexistent leaf alone does not reliably resolve its ancestors.
        // Reject symlink components before creating any directories.
        var component = module.directory
        for part in ["", "src", "main", "res", directory, name + suffix] {
            if !part.isEmpty { component.appendPathComponent(part) }
            if (try? component.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw ImportError.unsafeDestination
            }
        }
        let root = module.directory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard target.resolvingSymlinksInPath().path.hasPrefix(root) else { throw ImportError.unsafeDestination }
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)) ?? []
        guard !existing.contains(where: { resourceName($0).lowercased() == name }) else { throw ImportError.conflict }
        return target
    }

    public static func imageData(source: URL) throws -> Data {
        guard source.isFileURL, extensions.contains(source.pathExtension.lowercased()),
              (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw ImportError.invalidImage
        }
        let data = try Data(contentsOf: source)
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(image) > 0,
              let type = CGImageSourceGetType(image) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              CGImageSourceCreateImageAtIndex(image, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil else {
            throw ImportError.invalidImage
        }
        let expected = ["png": "public.png", "jpg": "public.jpeg", "jpeg": "public.jpeg", "webp": "org.webmproject.webp"]
        guard expected[source.pathExtension.lowercased()] == type else { throw ImportError.invalidImage }
        return data
    }

    /// No writes occur before explicit confirmation. Never replaces an existing file.
    @discardableResult
    public static func importImage(source: URL, module: AndroidResourceModule,
                                   directory: String, name: String) throws -> URL {
        let data = try imageData(source: source)
        let target = try destination(source: source, module: module, directory: directory, name: name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Check again after creating directories, including any existing symlink components.
        _ = try destination(source: source, module: module, directory: directory, name: name)
        try data.write(to: target, options: .withoutOverwriting)
        return target
    }

    public enum ImportError: LocalizedError {
        case invalidName, invalidImage, conflict, unsafeDestination
        public var errorDescription: String? {
            switch self {
            case .invalidName: return L("Use lowercase letters, digits and underscores; do not start with a digit.")
            case .invalidImage: return L("Choose a valid PNG, JPEG or WebP image.")
            case .conflict: return L("A resource with this name already exists. Choose another name.")
            case .unsafeDestination: return L("The resource destination contains a symbolic link or points outside the selected module.")
            }
        }
    }
}
