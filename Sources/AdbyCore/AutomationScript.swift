import Foundation

/// A headless scenario that drives the selected device and captures evidence.
///
/// The format is deliberately tiny and closed: a fixed set of actions with
/// explicit fields, no shell, no arbitrary paths, no network. Unknown keys are
/// rejected rather than ignored, so a typo cannot silently skip a step.
public enum AutomationScript {
    public static let schemaVersion = 1
    public static let maximumSteps = 200

    public enum ExitCode: Int32 {
        /// Every step ran; assertions passed. Note that a passing scenario proves
        /// nothing about behavior it did not assert.
        case passed = 0
        case assertionFailed = 2
        case environmentMissing = 3
        case invalidScript = 4
    }

    public struct Document: Equatable, Sendable {
        public var name: String
        public var steps: [Step]
    }

    public struct Step: Equatable, Sendable {
        public enum Action: String, Sendable, CaseIterable {
            case capture, dumpTree, tap, swipe, type, waitFor, assertExists, assertBounds
        }

        public var action: Action
        public var x: Int?
        public var y: Int?
        public var toX: Int?
        public var toY: Int?
        public var durationMs: Int?
        public var text: String?
        public var resourceID: String?
        /// Relative file name, never a path. Defaults are chosen by the runner.
        public var output: String?
        public var timeoutMs: Int?
        public var minWidth: Int?
        public var minHeight: Int?
        public var maxWidth: Int?
        public var maxHeight: Int?

        public init(action: Action, x: Int? = nil, y: Int? = nil, toX: Int? = nil, toY: Int? = nil,
                    durationMs: Int? = nil, text: String? = nil, resourceID: String? = nil,
                    output: String? = nil, timeoutMs: Int? = nil,
                    minWidth: Int? = nil, minHeight: Int? = nil, maxWidth: Int? = nil, maxHeight: Int? = nil) {
            self.action = action; self.x = x; self.y = y; self.toX = toX; self.toY = toY
            self.durationMs = durationMs; self.text = text; self.resourceID = resourceID
            self.output = output; self.timeoutMs = timeoutMs
            self.minWidth = minWidth; self.minHeight = minHeight; self.maxWidth = maxWidth; self.maxHeight = maxHeight
        }
    }

    public struct Violation: Error, LocalizedError, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public static func parse(_ data: Data) throws -> Document {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let root = object as? [String: Any] else {
            throw Violation("The script must be a JSON object")
        }
        try rejectUnknown(root.keys, allowed: ["schemaVersion", "name", "steps"], where: "the script")
        guard let version = root["schemaVersion"] as? Int, version == schemaVersion else {
            throw Violation("schemaVersion must be \(schemaVersion)")
        }
        let name = (root["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Violation("The script needs a name") }
        guard let rawSteps = root["steps"] as? [[String: Any]] else {
            throw Violation("steps must be an array of step objects")
        }
        guard !rawSteps.isEmpty else { throw Violation("The script has no steps") }
        guard rawSteps.count <= maximumSteps else {
            throw Violation("At most \(maximumSteps) steps are allowed")
        }
        let steps = try rawSteps.enumerated().map { try step($0.element, index: $0.offset) }
        return Document(name: name, steps: steps)
    }

    private static func allowedKeys(for action: Step.Action) -> Set<String> {
        switch action {
        case .capture, .dumpTree: return ["action", "output"]
        case .tap: return ["action", "x", "y"]
        case .swipe: return ["action", "x", "y", "toX", "toY", "durationMs"]
        case .type: return ["action", "text"]
        case .waitFor: return ["action", "durationMs"]
        case .assertExists: return ["action", "resourceID", "text", "timeoutMs"]
        case .assertBounds: return ["action", "resourceID", "timeoutMs", "minWidth", "minHeight", "maxWidth", "maxHeight"]
        }
    }

    private static func step(_ raw: [String: Any], index: Int) throws -> Step {
        let where_ = "step \(index + 1)"
        guard let rawAction = raw["action"] as? String, let action = Step.Action(rawValue: rawAction) else {
            throw Violation("\(where_): unknown action \(raw["action"] ?? "missing")")
        }
        try rejectUnknown(raw.keys, allowed: allowedKeys(for: action), where: where_)
        func int(_ key: String, range: ClosedRange<Int>? = nil, required: Bool = false) throws -> Int? {
            guard let value = raw[key] else {
                if required { throw Violation("\(where_): \(key) is required for \(action.rawValue)") }
                return nil
            }
            guard let number = value as? Int else { throw Violation("\(where_): \(key) must be an integer") }
            if let range, !range.contains(number) {
                throw Violation("\(where_): \(key) must be within \(range.lowerBound)...\(range.upperBound)")
            }
            return number
        }
        func output(_ suffix: String) throws -> String? {
            guard let raw = raw["output"] else { return nil }
            guard let name = raw as? String, AppleScriptSafeName.isSafe(name), name.hasSuffix(suffix) else {
                throw Violation("\(where_): output must be a file name ending in \(suffix), never a path")
            }
            return name
        }
        let step = Step(action: action,
                         x: try int("x", range: 0...200_000), y: try int("y", range: 0...200_000),
                         toX: try int("toX", range: 0...200_000), toY: try int("toY", range: 0...200_000),
                         durationMs: try int("durationMs", range: 0...60_000),
                         text: raw["text"] as? String,
                         resourceID: raw["resourceID"] as? String,
                         output: action == .capture ? try output(".png") : (action == .dumpTree ? try output(".json") : nil),
                         timeoutMs: try int("timeoutMs", range: 100...30_000),
                         minWidth: try int("minWidth", range: 0...20_000),
                         minHeight: try int("minHeight", range: 0...20_000),
                         maxWidth: try int("maxWidth", range: 0...20_000),
                         maxHeight: try int("maxHeight", range: 0...20_000))
        try validate(step, where: where_)
        return step
    }

    private static func validate(_ step: Step, where where_: String) throws {
        switch step.action {
        case .capture, .dumpTree:
            break
        case .tap:
            guard step.x != nil, step.y != nil else { throw Violation("\(where_): tap needs x and y") }
        case .swipe:
            guard step.x != nil, step.y != nil, step.toX != nil, step.toY != nil else {
                throw Violation("\(where_): swipe needs x, y, toX and toY")
            }
            if let duration = step.durationMs, !(50...5_000).contains(duration) {
                throw Violation("\(where_): swipe durationMs must be within 50...5000")
            }
        case .type:
            guard let text = step.text, !text.isEmpty else { throw Violation("\(where_): type needs text") }
            guard MirrorProtocol.canInjectAsText(text) else {
                throw Violation("\(where_): type only supports ASCII; the device keyboard map rejects other characters")
            }
            guard text.utf8.count <= MirrorProtocol.injectTextMaxLength else {
                throw Violation("\(where_): text exceeds \(MirrorProtocol.injectTextMaxLength) bytes")
            }
        case .waitFor:
            guard let duration = step.durationMs else { throw Violation("\(where_): waitFor needs durationMs") }
            guard duration > 0 else { throw Violation("\(where_): waitFor needs a positive durationMs") }
        case .assertExists:
            guard !(step.resourceID ?? "").isEmpty || !(step.text ?? "").isEmpty else {
                throw Violation("\(where_): assertExists needs resourceID or text")
            }
        case .assertBounds:
            guard !(step.resourceID ?? "").isEmpty else { throw Violation("\(where_): assertBounds needs resourceID") }
            guard step.minWidth != nil || step.minHeight != nil || step.maxWidth != nil || step.maxHeight != nil else {
                throw Violation("\(where_): assertBounds needs at least one of minWidth, minHeight, maxWidth, maxHeight")
            }
        }
    }

    private static func rejectUnknown<S: Sequence>(_ keys: S, allowed: Set<String>, where where_: String) throws {
        let unknown = Set(keys.map { String(describing: $0) }).subtracting(allowed)
        guard unknown.isEmpty else {
            throw Violation("\(where_): unknown field \(unknown.sorted().joined(separator: ", "))")
        }
    }

    /// File names only: no separators, no traversal, no hidden files.
    private enum AppleScriptSafeName {
        static func isSafe(_ name: String) -> Bool {
            guard !name.isEmpty, name.count <= 120, !name.hasPrefix("."),
                  !name.contains("/"), !name.contains("\\"), !name.contains("..") else { return false }
            return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
        }
    }
}
