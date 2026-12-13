import Foundation

/// One entry of an `acp.json` `agent_servers` map, the file Android Studio and
/// Zed use. `command` agents are launchable subprocesses; `version`-only entries
/// are implemented inside the host and cannot be spawned by Adby.
public struct ACPAgentDefinition: Sendable, Equatable, Identifiable {
    public var name: String
    public var command: String?
    public var args: [String]
    public var env: [String: String]
    public var version: String?

    public var id: String { name }
    public var isLaunchable: Bool { command != nil }

    public init(
        name: String,
        command: String? = nil,
        args: [String] = [],
        env: [String: String] = [:],
        version: String? = nil
    ) {
        self.name = name
        self.command = command
        self.args = args
        self.env = env
        self.version = version
    }

    public init?(name: String, json: JSONValue) {
        guard let object = json.objectValue else { return nil }
        let command = object["command"]?.stringValue
        let args = object["args"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let env = (object["env"]?.objectValue ?? [:]).compactMapValues(\.stringValue)
        let version = object["version"]?.stringValue
        guard command != nil || version != nil else { return nil }
        self.init(name: name, command: command, args: args, env: env, version: version)
    }
}

public struct ACPAgentRegistry: Sendable, Equatable {
    public var agents: [ACPAgentDefinition]

    public var launchable: [ACPAgentDefinition] { agents.filter(\.isLaunchable) }

    public init(agents: [ACPAgentDefinition]) {
        self.agents = agents
    }

    public init(json: JSONValue) {
        let servers = json["agent_servers"]?.objectValue ?? [:]
        self.agents = servers
            .compactMap { ACPAgentDefinition(name: $0.key, json: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func load(from url: URL) throws -> ACPAgentRegistry {
        let data = try Data(contentsOf: url)
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        let registry = ACPAgentRegistry(json: json)
        guard !registry.agents.isEmpty else {
            throw ACPConnectionError.malformedResponse("no agent_servers in \(url.lastPathComponent)")
        }
        return registry
    }

    public static func defaultURL(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent(".android/studio/agent/acp.json")
    }

    /// Known `agent_servers` files, most specific first. Any ACP host that uses
    /// this schema (Android Studio, Zed, a checked-in project file) works.
    public static func candidates(
        home: String = NSHomeDirectory(),
        projectPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        var urls: [URL] = []
        if let override = environment["ADBY_ACP_CONFIG"], !override.isEmpty {
            urls.append(URL(fileURLWithPath: override))
        }
        if let projectPath, !projectPath.isEmpty {
            let project = URL(fileURLWithPath: projectPath)
            urls.append(project.appendingPathComponent(".adby/acp.json"))
            urls.append(project.appendingPathComponent("acp.json"))
        }
        urls.append(defaultURL(home: home))
        urls.append(
            URL(fileURLWithPath: home).appendingPathComponent(".config/zed/settings.json")
        )
        return urls
    }

    public static func discover(
        home: String = NSHomeDirectory(),
        projectPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (url: URL, registry: ACPAgentRegistry)? {
        for url in candidates(home: home, projectPath: projectPath, environment: environment) {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let registry = try? load(from: url) else { continue }
            return (url, registry)
        }
        return nil
    }
}
