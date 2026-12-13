import Foundation

/// Host-observed evidence. Missing intervals mean unknown, never "captured now".
public struct ReviewCapture: Codable, Equatable, Sendable {
    public enum Completeness: String, Codable, Sendable { case complete, screenshotOnly, unknown }
    public struct Interval: Codable, Equatable, Sendable {
        public var startedAt: Date
        public var finishedAt: Date
        public init(startedAt: Date, finishedAt: Date) {
            self.startedAt = startedAt; self.finishedAt = finishedAt
        }
    }
    public var id: String
    public var deviceSerial: String
    public var screenshot: Interval?
    public var layout: Interval?
    public var rotation: Int?
    public var warnings: [String]
    public var completeness: Completeness?

    public init(id: String, deviceSerial: String, screenshot: Interval? = nil,
                layout: Interval? = nil, rotation: Int? = nil, warnings: [String] = [],
                completeness: Completeness? = .unknown) {
        self.id = id; self.deviceSerial = deviceSerial; self.screenshot = screenshot
        self.layout = layout; self.rotation = rotation; self.warnings = warnings
        self.completeness = completeness
    }
}

public struct ReviewProject: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var path: String
    public init(id: String, path: String) {
        self.id = id; self.path = Self.normalizedPath(path)
    }
    public static func normalizedPath(_ path: String) -> String {
        path.isEmpty ? "" : URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}

public enum ReviewSaveState: Equatable, Sendable {
    case loading, saved, pending, saving, failed(String)
}

public enum ReviewCanvasState: Equatable, Sendable {
    case liveCapture(id: String?)
    case savedPage(sessionID: String, pageID: String)
}

/// Value projection of the repository, not a second writable session.
public struct ReviewWorkspaceSnapshot: Sendable {
    public let session: DesignReview.Session
    public let generation: UInt64
    public let canUndo: Bool
    public init(session: DesignReview.Session, generation: UInt64, canUndo: Bool) {
        self.session = session; self.generation = generation; self.canUndo = canUndo
    }
}
