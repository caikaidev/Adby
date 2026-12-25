import Foundation

/// Re-checks saved annotations against a fresh capture. Pure comparison logic:
/// the app captures the page and renders the screenshots.
public enum ReviewVerification {
    public enum Verdict: String, Sendable, Equatable {
        /// Measured value matches the expected value.
        case passed
        /// The annotated view was found but the measured value differs.
        case failed
        /// The annotated view could not be found in the new capture.
        case notFound
        /// No measurable expectation (region, text-only or visual issue).
        case manual
    }

    public struct Outcome: Sendable, Equatable, Identifiable {
        public var annotationID: String
        public var number: Int
        public var verdict: Verdict
        public var expected: String
        /// Fresh measured value, or a short explanation for notFound/manual.
        public var actual: String
        /// One-line summary shown in the sheet and sent back to the agent.
        public var detail: String
        /// Bounds of the matched view in the new capture, for the crop.
        public var matchedBounds: PageInspection.Rect?
        /// Label of the compared property, e.g. "Text Size".
        public var propertyLabel: String

        public var id: String { annotationID }

        public init(annotationID: String, number: Int, verdict: Verdict, expected: String,
                    actual: String, detail: String, matchedBounds: PageInspection.Rect?,
                    propertyLabel: String = "") {
            self.annotationID = annotationID; self.number = number; self.verdict = verdict
            self.expected = expected; self.actual = actual; self.detail = detail
            self.matchedBounds = matchedBounds; self.propertyLabel = propertyLabel
        }
    }

    // MARK: - Verify

    public static func verify(
        _ annotation: DesignReview.Annotation,
        in nodes: [PageInspection.Node],
        density: Int?,
        boundsKind: PageInspection.BoundsKind = .unknown,
        pageChanged: Bool = false
    ) -> Outcome {
        let target = annotation.target
        switch target.kind {
        case .region:
            return outcome(annotation, .manual, expected: annotation.expected,
                           actual: L("Region"),
                           detail: L("Regions and visual issues need a new-screenshot check"),
                           bounds: target.bounds)
        case .measure:
            if pageChanged {
                return outcome(annotation, .manual, expected: annotation.expected, actual: "",
                               detail: L("The page changed during capture; confirm the result manually"),
                               bounds: target.bounds)
            }
            if let reason = automaticComparisonRefusal(target: target, current: boundsKind) {
                return outcome(annotation, .manual, expected: annotation.expected, actual: "",
                               detail: reason, bounds: target.bounds)
            }
            return verifyMeasurement(annotation, in: nodes, density: density)
        case .node:
            if pageChanged {
                return outcome(annotation, .manual, expected: annotation.expected, actual: "",
                               detail: L("The page changed during capture; confirm the result manually"),
                               bounds: target.bounds)
            }
            if let reason = automaticComparisonRefusal(target: target, current: boundsKind) {
                return outcome(annotation, .manual, expected: annotation.expected, actual: "",
                               detail: reason, bounds: target.bounds)
            }
            return verifyNode(annotation, in: nodes, density: density)
        }
    }

    /// Accessibility or unknown rectangles are not design values. Both the saved
    /// annotation and the fresh capture must use the same measurable bounds kind.
    private static func automaticComparisonRefusal(target: DesignReview.Target,
                                                  current: PageInspection.BoundsKind) -> String? {
        guard current == .layout else {
            return L("The new capture uses %@ bounds; confirm the result manually", current.rawValue)
        }
        if let saved = target.boundsKind, saved != .layout {
            return L("This annotation was saved with %@ bounds; automatic comparison is not available", saved.rawValue)
        }
        return nil
    }

    private static func verifyNode(
        _ annotation: DesignReview.Annotation,
        in nodes: [PageInspection.Node],
        density: Int?
    ) -> Outcome {
        let target = annotation.target
        guard let locator = target.locator else {
            return outcome(annotation, .manual, expected: annotation.expected, actual: "",
                           detail: L("No view locator was saved for this annotation"), bounds: target.bounds)
        }
        guard let node = DesignReview.bestMatch(for: locator, bounds: target.bounds, in: nodes) else {
            return outcome(annotation, .notFound, expected: annotation.expected, actual: "",
                           detail: L("The annotated view was not found in the new capture"),
                           bounds: nil)
        }
        let bounds = node.bounds
        if let kind = node.boundsKind, let reason = automaticComparisonRefusal(target: target, current: kind) {
            return outcome(annotation, .manual, expected: annotation.expected, actual: "", detail: reason, bounds: bounds)
        }
        let focus = annotation.focus
        let expected = annotation.expected.trimmingCharacters(in: .whitespacesAndNewlines)
        let fresh = DesignReview.actualProperties(of: node, density: density)
        guard let focus, let current = fresh.first(where: { $0.key == focus }) else {
            let measured = fresh.prefix(2).map { "\($0.label): \($0.value)" }.joined(separator: L("; "))
            return outcome(annotation, .manual, expected: expected, actual: measured,
                           detail: L("No automatic acceptance value; compare the new screenshot with the expected result"),
                           bounds: bounds)
        }
        guard !expected.isEmpty else {
            return outcome(annotation, .manual, expected: "", actual: current.value,
                           detail: L("No expected value; compare %@ with the description", current.label),
                           bounds: bounds, propertyLabel: current.label)
        }
        let passed = matches(expected: expected, actual: current.value)
        return outcome(
            annotation,
            passed ? .passed : .failed,
            expected: expected,
            actual: current.value,
            detail: passed
                ? L("%@ = %@", current.label, current.value)
                : L("%@ = %@, expected %@", current.label, current.value, expected),
            bounds: bounds,
            propertyLabel: current.label
        )
    }

    private static func verifyMeasurement(
        _ annotation: DesignReview.Annotation,
        in nodes: [PageInspection.Node],
        density: Int?
    ) -> Outcome {
        let target = annotation.target
        guard let locator = target.locator, let other = target.other,
              let a = DesignReview.bestMatch(for: locator, bounds: target.bounds, in: nodes),
              let b = DesignReview.bestMatch(for: other, bounds: nil, in: nodes),
              let ab = a.bounds, let bb = b.bounds else {
            return outcome(annotation, .notFound, expected: annotation.expected, actual: "",
                           detail: L("The measured views were not found in the new capture"), bounds: nil)
        }
        for kind in [a.boundsKind, b.boundsKind].compactMap({ $0 }) {
            if let reason = automaticComparisonRefusal(target: target, current: kind) {
                return outcome(annotation, .manual, expected: annotation.expected, actual: "",
                               detail: reason, bounds: DesignReview.union(ab, bb))
            }
        }
        let index = annotation.focus.flatMap { Int($0.split(separator: ".").last ?? "") }
        let lines = PageInspection.measure(from: ab, to: bb)
        guard let index, lines.indices.contains(index) else {
            return outcome(annotation, .manual, expected: annotation.expected, actual: "",
                           detail: L("The saved measurement could not be matched to a measurement line"),
                           bounds: DesignReview.union(ab, bb))
        }
        let line = lines[index]
        let dp = density.map { PageInspection.formatPX(line.length, density: $0) } ?? "\(line.length)px?"
        let actual = L("%@ dp (%@ px)", dp, line.length)
        let expected = annotation.expected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expected.isEmpty else {
            return outcome(annotation, .manual, expected: "", actual: actual,
                           detail: L("No expected value; compare the spacing with the description"),
                           bounds: DesignReview.union(ab, bb), propertyLabel: L("Spacing"))
        }
        let passed = matches(expected: expected, actual: actual)
        return outcome(
            annotation,
            passed ? .passed : .failed,
            expected: expected,
            actual: actual,
            detail: passed ? actual : L("%@, expected %@", actual, expected),
            bounds: DesignReview.union(ab, bb),
            propertyLabel: L("Spacing")
        )
    }

    private static func outcome(
        _ annotation: DesignReview.Annotation,
        _ verdict: Verdict,
        expected: String,
        actual: String,
        detail: String,
        bounds: PageInspection.Rect?,
        propertyLabel: String = ""
    ) -> Outcome {
        Outcome(annotationID: annotation.id, number: annotation.number, verdict: verdict,
                expected: expected, actual: actual, detail: detail, matchedBounds: bounds,
                propertyLabel: propertyLabel)
    }

    // MARK: - Value comparison

    /// Numeric comparisons tolerate unit and whitespace differences (`8dp` vs
    /// `8`, `14 sp` vs `14sp`); other values compare case-insensitively without
    /// whitespace and accept a longer actual value with the expected prefix
    /// (e.g. `#FF0000` vs `#FF0000 (red)`). Deterministic and testable.
    public static func matches(expected: String, actual: String) -> Bool {
        let e = normalized(expected)
        let a = normalized(actual)
        guard !e.isEmpty else { return false }
        if e == a { return true }
        if let en = bareNumber(e) {
            return leadingNumber(a) == en
        }
        return a.hasPrefix(e)
    }

    static func normalized(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let numberPattern = try! NSRegularExpression(pattern: "^([-+]?[0-9]+(?:\\.[0-9]+)?)")
    private static let bareNumberPattern = try! NSRegularExpression(pattern: "^[-+]?[0-9]+(?:\\.[0-9]+)?[a-zA-Z%]*$")

    /// `8`, `8dp`, `14.5sp`, `100%` → the leading number; nil when the string
    /// is not just a number with an optional unit.
    private static func bareNumber(_ normalized: String) -> Double? {
        let range = NSRange(normalized.startIndex..., in: normalized)
        guard bareNumberPattern.firstMatch(in: normalized, range: range) != nil else { return nil }
        return leadingNumber(normalized)
    }

    private static func leadingNumber(_ normalized: String) -> Double? {
        let range = NSRange(normalized.startIndex..., in: normalized)
        guard let match = numberPattern.firstMatch(in: normalized, range: range),
              let numberRange = Range(match.range(at: 1), in: normalized) else { return nil }
        return Double(normalized[numberRange])
    }

    // MARK: - Message

    public static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// Small follow-up message for the same agent session; references the
    /// original annotation numbers so no Markdown has to be sent again.
    public static func message(
        _ outcomes: [Outcome],
        session: DesignReview.Session,
        date: Date = Date()
    ) -> String {
        let passed = outcomes.filter { $0.verdict == .passed }.count
        var lines = [
            L("Design review re-check · %@ · %@ · %@ of %@ annotations passed",
              timestamp(date), session.displayTitle, passed, outcomes.count),
            ""
        ]
        for outcome in outcomes.sorted { $0.number < $1.number } {
            switch outcome.verdict {
            case .passed:
                lines.append("- #\(outcome.number) \(L("passed")): \(outcome.detail)")
            case .failed:
                lines.append("- #\(outcome.number) \(L("still failing")): \(outcome.detail)")
            case .notFound:
                lines.append("- #\(outcome.number) \(L("not found")): \(outcome.detail)")
            case .manual:
                lines.append("- #\(outcome.number) \(L("needs manual check")): \(outcome.detail)")
            }
        }
        lines.append("")
        lines.append(L("Fix the still-failing items and reply when done; screenshots of this re-check stay in Adby."))
        return lines.joined(separator: "\n")
    }
}
