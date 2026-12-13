import Foundation

/// One device-wide `ps` observation. Snapshots are retained when a PID is reused.
public struct LogcatProcessMetadata: Hashable {
    public let pid: Int
    public let processName: String
    public let uid: Int?

    public init(pid: Int, processName: String, uid: Int? = nil) {
        self.pid = pid
        self.processName = processName
        self.uid = uid
    }
}

public struct LogcatProcessSnapshot: Hashable {
    public let process: LogcatProcessMetadata
    public let observedAt: Date

    public init(process: LogcatProcessMetadata, observedAt: Date) {
        self.process = process
        self.observedAt = observedAt
    }
}

public struct LogcatPackageMetadata: Hashable {
    public let packageName: String
    public let uid: Int

    public init(packageName: String, uid: Int) {
        self.packageName = packageName
        self.uid = uid
    }
}

/// The identity resolved for one entry. Once passed to `LogcatEntry`, these values
/// are immutable and do not change when the device metadata is refreshed.
public struct LogcatAttribution: Hashable {
    public let processName: String?
    public let uid: Int?
    public let associatedPackage: String?

    public init(processName: String?, uid: Int?, associatedPackage: String?) {
        self.processName = processName
        self.uid = uid
        self.associatedPackage = associatedPackage
    }
}

/// Device-wide process and package metadata. Timestamped history distinguishes
/// old and new owners of a reused PID; generous per-PID/global caps keep metadata bounded.
public struct LogcatDeviceMetadataIndex {
    private static let maximumPIDs = 4_096
    private static let maximumSnapshotsPerPID = 32
    public private(set) var processSnapshots: [Int: [LogcatProcessSnapshot]] = [:]
    public private(set) var packagesByUID: [Int: Set<String>] = [:]

    public init() {}

    public init(processes: [LogcatProcessMetadata], packages: [LogcatPackageMetadata], observedAt: Date = Date()) {
        self.init()
        updateProcesses(processes, observedAt: observedAt)
        updatePackages(packages)
    }

    public mutating func updateProcesses(_ processes: [LogcatProcessMetadata], observedAt: Date = Date()) {
        for process in processes {
            recordProcess(process, observedAt: observedAt)
        }
    }

    public mutating func recordProcess(_ process: LogcatProcessMetadata, observedAt: Date = Date()) {
        if processSnapshots[process.pid] == nil, processSnapshots.count >= Self.maximumPIDs,
           let oldest = processSnapshots.compactMap({ pid, snapshots in
               snapshots.last.map { (pid: pid, observedAt: $0.observedAt) }
           }).min(by: { $0.observedAt < $1.observedAt }) {
            processSnapshots.removeValue(forKey: oldest.pid)
        }
        let snapshot = LogcatProcessSnapshot(process: process, observedAt: observedAt)
        var history = processSnapshots[process.pid] ?? []
        if let existing = history.firstIndex(where: { $0.observedAt == observedAt }) {
            history[existing] = snapshot
        } else {
            history.append(snapshot)
            history.sort { $0.observedAt < $1.observedAt }
            if history.count > Self.maximumSnapshotsPerPID { history.removeFirst(history.count - Self.maximumSnapshotsPerPID) }
        }
        processSnapshots[process.pid] = history
    }

    /// Replaces the current package inventory while leaving process history intact.
    public mutating func updatePackages(_ packages: [LogcatPackageMetadata]) {
        var index: [Int: Set<String>] = [:]
        for package in packages {
            index[package.uid, default: []].insert(package.packageName)
        }
        packagesByUID = index
    }

    public func process(pid: Int, at timestamp: Date) -> LogcatProcessMetadata? {
        processSnapshots[pid]?.last(where: { $0.observedAt <= timestamp })?.process
    }

    public func packages(uid: Int) -> Set<String> {
        packagesByUID[uid] ?? []
    }

    public func attribution(pid: Int?, uid: Int? = nil, at timestamp: Date) -> LogcatAttribution {
        let snapshot = pid.flatMap { self.process(pid: $0, at: timestamp) }
        // Logcat's own -v uid is authoritative. A conflicting PS snapshot belongs
        // to another owner of a reused PID and must not supply its process name.
        let process: LogcatProcessMetadata? = snapshot.flatMap { candidate in
            if let uid, let snapshotUID = candidate.uid, snapshotUID != uid { return nil }
            return candidate
        }
        let processName = process?.processName
        let resolvedUID = uid ?? process?.uid
        var package: String?
        if let resolvedUID {
            let candidates = packages(uid: resolvedUID)
            if let processName {
                // A process normally starts with its package name. This disambiguates
                // shared UIDs without picking an arbitrary package from a Set.
                let exact = candidates.filter { $0 == processName }
                let prefixed = candidates.filter { processName.hasPrefix($0 + ":") }
                let identified = exact.union(prefixed)
                if identified.count == 1 {
                    package = identified.first
                }
            }
            if package == nil, candidates.count == 1, processName == nil {
                package = candidates.first
            }
        }
        return LogcatAttribution(processName: processName, uid: resolvedUID, associatedPackage: package)
    }

    /// Parses and attributes a raw line in one operation, freezing its identity at ingest.
    public func ingest(_ raw: String, capturedAt: Date = Date(), deviceYear: Int? = nil) -> LogcatEntry {
        let parsed = LogcatEntry(raw, capturedAt: capturedAt, deviceYear: deviceYear)
        // Recent device timestamps let backlogged lines resolve against the process
        // that owned the PID at log time. Fall back to receipt time when the device
        // clock is clearly skewed; PS snapshot times use the host clock.
        let attributionTime = parsed.deviceTimestamp.flatMap {
            abs($0.timeIntervalSince(capturedAt)) <= 300 ? $0 : nil
        } ?? capturedAt
        let attribution = attribution(pid: parsed.pid, uid: parsed.uid, at: attributionTime)
        return parsed.withAttribution(associatedPackage: attribution.associatedPackage,
                                      processName: attribution.processName, uid: attribution.uid)
    }
}

/// The complete, uncapped Logcat filter stack. Every enabled component is ANDed.
public struct LogcatFilterPipeline {
    public var selectedPackage: String?
    public var appOnly: Bool
    public var selectedProcessName: String?
    public var selectedPID: Int?
    public var minimumLevel: String
    public var rules: LogcatRuleSet.Compiled?
    public var query: LogcatQuery
    public var now: Date

    public init(selectedPackage: String? = nil, appOnly: Bool = false,
                selectedProcessName: String? = nil, selectedPID: Int? = nil,
                minimumLevel: String = "ALL", rules: LogcatRuleSet.Compiled? = nil,
                query: LogcatQuery = .empty, now: Date = Date()) {
        self.selectedPackage = selectedPackage
        self.appOnly = appOnly
        self.selectedProcessName = selectedProcessName
        self.selectedPID = selectedPID
        self.minimumLevel = minimumLevel
        self.rules = rules
        self.query = query
        self.now = now
    }

    public init(selectedPackage: String? = nil, appOnly: Bool = false,
                selectedProcessName: String? = nil, selectedPID: Int? = nil,
                minimumLevel: String = "ALL", ruleSet: LogcatRuleSet,
                query: LogcatQuery = .empty, now: Date = Date()) {
        self.init(selectedPackage: selectedPackage, appOnly: appOnly,
                  selectedProcessName: selectedProcessName, selectedPID: selectedPID,
                  minimumLevel: minimumLevel, rules: ruleSet.compile(), query: query, now: now)
    }

    public func matches(_ entry: LogcatEntry) -> Bool {
        if appOnly, let selectedPackage, !selectedPackage.isEmpty {
            guard entry.associatedPackage == selectedPackage else { return false }
        }
        if let selectedProcessName, entry.processName != selectedProcessName { return false }
        if let selectedPID, entry.pid != selectedPID { return false }
        if minimumLevel != "ALL" {
            guard let level = entry.level,
                  let actual = LogcatQuery.levelOrder.firstIndex(of: level),
                  let minimum = LogcatQuery.levelOrder.firstIndex(of: minimumLevel),
                  actual >= minimum else { return false }
        }
        let context = LogcatQuery.Context(selectedPackage: selectedPackage, now: now)
        if let rules, !rules.matches(entry, context: context) { return false }
        return query.matches(entry, context: context)
    }

    /// Filters the entire input. Presentation limits belong to the UI, not this pipeline.
    public func filter(_ entries: [LogcatEntry]) -> [LogcatEntry] {
        entries.filter(matches)
    }
}
