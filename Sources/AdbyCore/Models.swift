import Foundation

public struct ConnectedDevice: Hashable, Identifiable {
    public let serial: String
    public let state: String
    public let model: String
    public var id: String { serial }
    public var ready: Bool { state == "device" }

    public init(serial: String, state: String, model: String) {
        self.serial = serial
        self.state = state
        self.model = model
    }
}

public enum DeviceParser {
    public static func parse(_ text: String) -> [ConnectedDevice] {
        text.split(separator: "\n")
            .compactMap { line -> ConnectedDevice? in
                let parts = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard parts.count >= 2, parts[0] != "List", !parts[0].hasPrefix("*") else { return nil }
                let validStates = Set(["device", "offline", "unauthorized", "recovery", "sideload", "bootloader", "no permissions"])
                guard validStates.contains(parts[1]) else { return nil }
                let modelField = parts.first(where: { $0.hasPrefix("model:") })
                let model = modelField.map { String($0.dropFirst("model:".count)).replacingOccurrences(of: "_", with: " ") }
                    ?? parts[0]
                return ConnectedDevice(serial: parts[0], state: parts[1], model: model)
            }
    }
}

/// Selection policy for device list updates. A previously chosen serial is
/// sticky: never redirect a build/install operation to a different device.
public struct DeviceSelectionTransition: Equatable {
    public let serial: String
    public let isReady: Bool
    public let disconnected: Bool
    public let reconnected: Bool
    public let selectionChanged: Bool

    public static func resolve(selection: String, before: [ConnectedDevice], after: [ConnectedDevice], autoSelectIfEmpty: Bool = true) -> Self {
        let next = (selection.isEmpty && autoSelectIfEmpty) ? (after.first(where: \.ready)?.serial ?? "") : selection
        let oldReady = before.contains { $0.serial == next && $0.ready }
        let newReady = after.contains { $0.serial == next && $0.ready }
        return Self(serial: next, isReady: newReady,
                    disconnected: oldReady && !newReady,
                    reconnected: !oldReady && newReady,
                    selectionChanged: next != selection)
    }
}

public struct ActionConfig: Codable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let command: String
    public let confirm: Bool
    /// Defaults to true: unknown scripts must not run against a missing device.
    public let requiresDevice: Bool

    public init(id: String, title: String, command: String, confirm: Bool = false, requiresDevice: Bool = true) {
        self.id = id
        self.title = title
        self.command = command
        self.confirm = confirm
        self.requiresDevice = requiresDevice
    }

    enum CodingKeys: String, CodingKey { case id, title, command, confirm, requiresDevice }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        command = try c.decode(String.self, forKey: .command)
        confirm = try c.decodeIfPresent(Bool.self, forKey: .confirm) ?? false
        requiresDevice = try c.decodeIfPresent(Bool.self, forKey: .requiresDevice) ?? true
    }
}

public struct ProjectConfig: Codable {
    public var packageName: String
    public var actions: [ActionConfig]
    /// Extra source directories searched by the page inspector, relative to the
    /// project root or absolute, e.g. composite-build libraries in sibling folders.
    public var sourceRoots: [String]
    public var sourceEditor: SourceEditor?

    enum CodingKeys: String, CodingKey {
        case packageName = "package"
        case actions
        case sourceRoots
        case sourceEditor
    }

    public init(packageName: String, actions: [ActionConfig], sourceRoots: [String] = []) {
        self.packageName = packageName
        self.actions = actions
        self.sourceRoots = sourceRoots
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        packageName = try c.decode(String.self, forKey: .packageName)
        actions = try c.decode([ActionConfig].self, forKey: .actions)
        sourceRoots = try c.decodeIfPresent([String].self, forKey: .sourceRoots) ?? []
        sourceEditor = try c.decodeIfPresent(SourceEditor.self, forKey: .sourceEditor)
    }

    /// Absolute, standardized paths of the existing extra source roots.
    public func resolvedSourceRoots(projectRoot: String) -> [String] {
        sourceRoots.compactMap { raw in
            let path = raw.hasPrefix("/") ? raw : projectRoot + "/" + raw
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir) && isDir.boolValue ? standardized : nil
        }
    }

    public static var fallback: ProjectConfig {
        ProjectConfig(packageName: "", actions: [
            ActionConfig(id: "build", title: "Build", command: "./gradlew :app:assembleDebug", requiresDevice: false),
            ActionConfig(id: "build-install", title: "Build & Install", command: "./gradlew :app:assembleDebug && adb -s \"$ADBY_DEVICE_SERIAL\" install -r app/build/outputs/apk/debug/app-debug.apk")
        ])
    }

    public static func load(projectRoot: URL) throws -> ProjectConfig {
        let path = projectRoot.appendingPathComponent(".adby.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return .fallback }
        return try JSONDecoder().decode(ProjectConfig.self, from: Data(contentsOf: path))
    }
}

public enum LogcatSystemEventKind: String, Hashable {
    case processStarted = "PROCESS STARTED"
    case processEnded = "PROCESS ENDED"
}

public struct LogcatEntry: Identifiable, Hashable {
    public let id: UUID
    public let raw: String
    public let pid: Int?
    public let tid: Int?
    public let uid: Int?
    public let level: String?
    public let tag: String?
    /// Whole line when the header cannot be parsed, so message filters still apply.
    public let message: String
    /// UTF-16 ranges inside `raw`, used for highlighting tag/message matches.
    public let tagRange: NSRange?
    public let messageRange: NSRange
    /// Host time when the line was read. This remains useful for buffering and diagnostics.
    public let capturedAt: Date
    /// Time from the logcat header. Lines without a year use the year nearest `capturedAt`.
    public let deviceTimestamp: Date?
    /// Resolved at capture time, so process restarts do not hide historical entries.
    public let associatedPackage: String?
    public let processName: String?
    public private(set) var systemEventKind: LogcatSystemEventKind?

    public init(_ raw: String, associatedPackage: String? = nil, processName: String? = nil,
                capturedAt: Date = Date(), deviceYear: Int? = nil) {
        self.id = UUID()
        self.raw = raw
        self.associatedPackage = associatedPackage
        self.processName = processName
        self.capturedAt = capturedAt
        let header = Self.headerTokens(raw)
        let parts = header.map { String(raw[$0]) }
        let levels: Set<String> = ["V", "D", "I", "W", "E", "F", "S"]
        var levelIndex: Int?
        var parsedTID: Int?
        // -v threadtime: [year-]date time PID TID level tag: message
        // -v threadtime -v uid: [year-]date time UID PID TID level tag: message
        if parts.count >= 6, parts[0].contains("-"), parts[1].contains(":") {
            if parts.count >= 7, let parsedUID = AndroidIdentity.uid(from: parts[2]),
               let parsedPID = Int(parts[3]), let tid = Int(parts[4]), levels.contains(parts[5]) {
                self.uid = parsedUID
                self.pid = parsedPID
                parsedTID = tid
                levelIndex = 5
            } else if let parsedPID = Int(parts[2]), let tid = Int(parts[3]), levels.contains(parts[4]) {
                self.uid = nil
                self.pid = parsedPID
                parsedTID = tid
                levelIndex = 4
            } else {
                self.uid = nil
                self.pid = nil
            }
        } else {
            self.uid = nil
            self.pid = nil
        }
        self.tid = parsedTID
        if parts.count >= 2, parts[0].contains("-"), parts[1].contains(":") {
            self.deviceTimestamp = Self.parseDeviceTimestamp(parts[0], parts[1], capturedAt: capturedAt,
                                                             explicitYear: deviceYear)
        } else {
            self.deviceTimestamp = nil
        }
        self.systemEventKind = nil
        guard let levelIndex else {
            self.level = nil
            self.tag = nil
            self.tagRange = nil
            self.message = raw
            self.messageRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            self.systemEventKind = Self.systemEventKind(in: raw)
            return
        }
        self.level = parts[levelIndex]
        // threadtime pads the tag ("Tag     : message"), so split on the first ": ".
        var rest = header[levelIndex].upperBound
        while rest < raw.endIndex, raw[rest].isWhitespace { rest = raw.index(after: rest) }
        let body = raw[rest...]
        if let colon = body.range(of: ": ") ?? (body.hasSuffix(":") ? body.index(before: body.endIndex)..<body.endIndex : nil) {
            var tagEnd = colon.lowerBound
            while tagEnd > rest, raw[raw.index(before: tagEnd)].isWhitespace { tagEnd = raw.index(before: tagEnd) }
            self.tag = String(raw[rest..<tagEnd])
            self.tagRange = NSRange(rest..<tagEnd, in: raw)
            self.message = String(raw[colon.upperBound...])
            self.messageRange = NSRange(colon.upperBound..<raw.endIndex, in: raw)
        } else {
            self.tag = nil
            self.tagRange = nil
            self.message = String(body)
            self.messageRange = NSRange(rest..<raw.endIndex, in: raw)
        }
        self.systemEventKind = Self.systemEventKind(in: message)
    }

    /// Creates a synthetic lifecycle row. It has no log level, so level filters do not
    /// accidentally treat it as an application log statement.
    public static func systemEvent(_ kind: LogcatSystemEventKind, processName: String? = nil,
                                   pid: Int? = nil, uid: Int? = nil, associatedPackage: String? = nil,
                                   capturedAt: Date = Date(), deviceTimestamp: Date? = nil) -> LogcatEntry {
        var fields = [kind.rawValue]
        if let pid { fields.append("pid=\(pid)") }
        if let uid { fields.append("uid=\(uid)") }
        if let processName { fields.append("process=\(processName)") }
        let entry = LogcatEntry(fields.joined(separator: " "), associatedPackage: associatedPackage,
                                processName: processName, capturedAt: capturedAt)
        return LogcatEntry(id: entry.id, raw: entry.raw, pid: pid, tid: nil, uid: uid, level: nil,
                           tag: nil, message: entry.message, tagRange: nil, messageRange: entry.messageRange,
                           capturedAt: capturedAt, deviceTimestamp: deviceTimestamp,
                           associatedPackage: associatedPackage, processName: processName, systemEventKind: kind)
    }

    /// Returns the same parsed row with identity frozen from device metadata.
    func withAttribution(associatedPackage: String?, processName: String?, uid: Int?) -> LogcatEntry {
        LogcatEntry(id: id, raw: raw, pid: pid, tid: tid, uid: uid, level: level, tag: tag,
                    message: message, tagRange: tagRange, messageRange: messageRange, capturedAt: capturedAt,
                    deviceTimestamp: deviceTimestamp, associatedPackage: associatedPackage,
                    processName: processName, systemEventKind: systemEventKind)
    }

    private init(id: UUID, raw: String, pid: Int?, tid: Int?, uid: Int?, level: String?, tag: String?,
                 message: String, tagRange: NSRange?, messageRange: NSRange, capturedAt: Date,
                 deviceTimestamp: Date?, associatedPackage: String?, processName: String?,
                 systemEventKind: LogcatSystemEventKind?) {
        self.id = id
        self.raw = raw
        self.pid = pid
        self.tid = tid
        self.uid = uid
        self.level = level
        self.tag = tag
        self.message = message
        self.tagRange = tagRange
        self.messageRange = messageRange
        self.capturedAt = capturedAt
        self.deviceTimestamp = deviceTimestamp
        self.associatedPackage = associatedPackage
        self.processName = processName
        self.systemEventKind = systemEventKind
    }

    private static func systemEventKind(in message: String) -> LogcatSystemEventKind? {
        if message.hasPrefix(LogcatSystemEventKind.processStarted.rawValue) { return .processStarted }
        if message.hasPrefix(LogcatSystemEventKind.processEnded.rawValue) { return .processEnded }
        return nil
    }

    private static func parseDeviceTimestamp(_ date: String, _ time: String, capturedAt: Date,
                                             explicitYear: Int?) -> Date? {
        let dateParts = date.split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
        let timeParts = time.split(separator: ":", omittingEmptySubsequences: false)
        guard timeParts.count == 3, let hour = Int(timeParts[0]), let minute = Int(timeParts[1]) else { return nil }
        let secondParts = timeParts[2].split(separator: ".", omittingEmptySubsequences: false)
        guard secondParts.count <= 2, let second = Int(secondParts[0]) else { return nil }
        let nanosecond: Int
        if secondParts.count == 2 {
            let fraction = secondParts[1]
            guard !fraction.isEmpty, fraction.allSatisfy(\.isNumber), fraction.count <= 9,
                  let value = Int(fraction) else { return nil }
            nanosecond = value * Int(pow(10.0, Double(9 - fraction.count)))
        } else {
            nanosecond = 0
        }
        let suppliedYear: Int?
        let monthDay: [Int]
        switch dateParts.count {
        case 2:
            suppliedYear = explicitYear
            monthDay = dateParts
        case 3:
            suppliedYear = dateParts[0]
            monthDay = Array(dateParts.dropFirst())
        default:
            return nil
        }
        guard (1...12).contains(monthDay[0]), (1...31).contains(monthDay[1]),
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func makeDate(year: Int) -> Date? {
            let components = DateComponents(year: year, month: monthDay[0], day: monthDay[1],
                                            hour: hour, minute: minute, second: second, nanosecond: nanosecond)
            guard let result = calendar.date(from: components) else { return nil }
            let validation = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: result)
            guard validation.year == year, validation.month == monthDay[0], validation.day == monthDay[1],
                  validation.hour == hour, validation.minute == minute, validation.second == second else { return nil }
            return result
        }
        if let suppliedYear { return makeDate(year: suppliedYear) }
        let hostYear = calendar.component(.year, from: capturedAt)
        // Logcat omits the year. Choosing the nearest occurrence handles New Year
        // log crossings and keeps old buffered lines on the correct side of midnight.
        return [hostYear - 1, hostYear, hostYear + 1].compactMap(makeDate).min {
            abs($0.timeIntervalSince(capturedAt)) < abs($1.timeIntervalSince(capturedAt))
        }
    }

    /// The first seven whitespace-separated tokens; enough for both header formats.
    private static func headerTokens(_ raw: String) -> [Range<String.Index>] {
        var tokens: [Range<String.Index>] = []
        var i = raw.startIndex
        while tokens.count < 7, i < raw.endIndex {
            while i < raw.endIndex, raw[i].isWhitespace { i = raw.index(after: i) }
            guard i < raw.endIndex else { break }
            let start = i
            while i < raw.endIndex, !raw[i].isWhitespace { i = raw.index(after: i) }
            tokens.append(start..<i)
        }
        return tokens
    }
    public func matches(search: String, minimumLevel: String, package: String?, processNames: Set<String> = []) -> Bool {
        if let package, !package.isEmpty, associatedPackage != package { return false }
        if !processNames.isEmpty && (processName == nil || !processNames.contains(processName!)) { return false }
        if !search.isEmpty && !raw.localizedCaseInsensitiveContains(search) { return false }
        let order = ["V", "D", "I", "W", "E", "F", "S"]
        if minimumLevel == "ALL" { return true }
        guard let level, let index = order.firstIndex(of: level),
              let minIndex = order.firstIndex(of: minimumLevel) else { return false }
        return index >= minIndex
    }
}
