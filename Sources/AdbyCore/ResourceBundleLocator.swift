import Foundation

/// Finds SwiftPM resource bundles for both a packaged `.app` (bundles in
/// `Contents/Resources` or next to the executable in `Contents/MacOS`) and a bare
/// or symlinked binary (bundles next to the real executable). Unlike the generated
/// `Bundle.module`, a miss returns `nil` instead of terminating the process.
public enum ResourceBundleLocator {
    public static func bundle(named name: String, anchor: AnyClass) -> Bundle? {
        bundle(named: name, in: searchDirectories(anchor: anchor))
    }

    public static func bundle(named name: String, in directories: [URL]) -> Bundle? {
        for directory in directories {
            let url = directory.appendingPathComponent(name + ".bundle", isDirectory: true)
            if let bundle = Bundle(url: url) { return bundle }
        }
        return nil
    }

    public static func searchDirectories(anchor: AnyClass,
                                         main: Bundle = .main,
                                         environment: [String: String] = ProcessInfo.processInfo.environment)
        -> [URL] {
        var directories: [URL] = []
        if let override = environment["PACKAGE_RESOURCE_BUNDLE_PATH"] ?? environment["PACKAGE_RESOURCE_BUNDLE_URL"] {
            directories.append(URL(fileURLWithPath: override))
        }
        let executable = main.executableURL
        let anchorBundle = Bundle(for: anchor)
        directories += [
            main.resourceURL,
            anchorBundle.resourceURL,
            main.bundleURL,
            executable?.deletingLastPathComponent(),
            executable?.resolvingSymlinksInPath().deletingLastPathComponent()
        ].compactMap { $0 }
        // SwiftPM's native test runner places package resources beside the test bundle.
        if anchorBundle.bundleURL.pathExtension == "xctest" {
            directories.append(anchorBundle.bundleURL.deletingLastPathComponent())
        }
        var seen = Set<String>()
        return directories.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }
}
