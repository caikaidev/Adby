import Foundation

/// Device package metadata read from platform-tools commands, not from the host IDE.
public struct InstalledApp: Identifiable, Hashable, Sendable {
    public let name: String
    public let uid: Int?
    /// nil means the device's package dump did not expose a parseable debug flag.
    public let debuggable: Bool?
    public var id: String { name }

    public init(name: String, uid: Int?, debuggable: Bool?) {
        self.name = name
        self.uid = uid
        self.debuggable = debuggable
    }
}

public enum AndroidIdentity {
    /// Android maps apps in user N to uid N*100000 + 10000 + appId.
    /// Isolated processes do not always follow this mapping and are handled by PID/name tracking.
    public static func uid(from value: String) -> Int? {
        if let numeric = Int(value) { return numeric }
        guard value.first == "u", let underscore = value.firstIndex(of: "_") else { return nil }
        let userPart = value[value.index(after: value.startIndex)..<underscore]
        guard let user = Int(userPart) else { return nil }
        let appPart = value[value.index(after: underscore)...]
        guard appPart.first == "a", let appId = Int(appPart.dropFirst()) else { return nil }
        return user * 100_000 + 10_000 + appId
    }
}

public enum PackageDiscovery {
    public static func parse(_ packageList: String, packageDump: String) -> [InstalledApp] {
        let flags = parseDebuggableFlags(packageDump)
        return packageList.split(separator: "\n").compactMap { raw -> InstalledApp? in
            let parts = raw.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard let field = parts.first, field.hasPrefix("package:") else { return nil }
            let name = String(field.dropFirst("package:".count))
            guard !name.isEmpty else { return nil }
            let uid = parts.first(where: { $0.hasPrefix("uid:") })
                .flatMap { Int($0.dropFirst("uid:".count)) }
            return InstalledApp(name: name, uid: uid, debuggable: flags[name])
        }.sorted { $0.name < $1.name }
    }

    /// Parse only the live `Packages:` section. Hidden-system-package snapshots may
    /// have different flags and must not overwrite the installed package's flags.
    public static func parseDebuggableFlags(_ dump: String) -> [String: Bool] {
        var flags: [String: Bool] = [:]
        var inPackages = false
        var package: String?
        for raw in dump.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == "Packages:" { inPackages = true; package = nil; continue }
            if line == "Hidden system packages:" { break }
            guard inPackages else { continue }
            if line.hasPrefix("Package ["), let close = line.firstIndex(of: "]") {
                package = String(line[line.index(line.startIndex, offsetBy: 9)..<close])
            } else if let package, (line.hasPrefix("flags=") || line.hasPrefix("pkgFlags=")) {
                let tokens = line.replacingOccurrences(of: "[", with: " ")
                    .replacingOccurrences(of: "]", with: " ")
                    .split(whereSeparator: { $0.isWhitespace })
                flags[package] = tokens.contains("DEBUGGABLE")
            }
        }
        return flags
    }
}

public struct AppProcess: Identifiable, Hashable, Sendable {
    public let pid: Int
    public let name: String
    public let uid: Int?
    public var id: Int { pid }

    public init(pid: Int, name: String, uid: Int?) {
        self.pid = pid
        self.name = name
        self.uid = uid
    }
}

public enum ProcessDiscovery {
    /// Expects `ps -A -o PID,NAME,UID`. Some devices emit USER instead of numeric UID.
    public static func parse(_ output: String) -> [AppProcess] {
        output.split(separator: "\n").compactMap { raw in
            let fields = raw.split(whereSeparator: { $0.isWhitespace })
            guard fields.count >= 2, let pid = Int(fields[0]) else { return nil }
            let name = String(fields[1])
            let uid = fields.count >= 3 ? AndroidIdentity.uid(from: String(fields[2])) : nil
            return AppProcess(pid: pid, name: name, uid: uid)
        }
    }

    public static func matches(_ process: AppProcess, package: InstalledApp) -> Bool {
        process.name == package.name || process.name.hasPrefix(package.name + ":") ||
        (package.uid != nil && process.uid == package.uid)
    }
}
