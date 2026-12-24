#if os(macOS)
import AppKit
import Foundation
import AdbyCore

extension PageInspectorModel {
    /// Crop of the live capture around a re-checked target, without pins.
    func liveCrop(for outcome: ReviewVerification.Outcome, margin: Int = 24) -> NSImage? {
        guard let bitmap, let image = bitmap.cgImage, let matched = outcome.matchedBounds else { return nil }
        let isRegion = review.indexPath(of: outcome.annotationID).map {
            review.pages[$0.page].annotations[$0.item].target.kind == .region
        } ?? false
        let bounds = isRegion ? matched : coordinateTransform.screenshotRect(matched)
        let full = CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        let rect = CGRect(x: bounds.x - margin, y: bounds.y - margin,
                          width: max(1, bounds.width + margin * 2),
                          height: max(1, bounds.height + margin * 2))
            .intersection(full)
        guard !rect.isEmpty, let part = image.cropping(to: rect) else { return nil }
        return NSImage(cgImage: part, size: NSSize(width: part.width, height: part.height))
    }

    /// Writes one re-check result into the annotation. A pass becomes `verified`;
    /// other verdicts keep the current status and record the evidence instead.
    @discardableResult
    func recordVerification(_ outcome: ReviewVerification.Outcome, at date: Date = Date()) async -> Bool {
        guard let at = review.indexPath(of: outcome.annotationID) else { return false }
        let pageID = review.pages[at.page].id
        var annotation = review.pages[at.page].annotations[at.item]
        let stamp = ReviewVerification.timestamp(date)
        switch outcome.verdict {
        case .passed:
            annotation.status = .verified
            annotation.agentNote = L("Verified %@: %@", stamp, outcome.detail)
        case .failed:
            annotation.agentNote = L("Re-check %@ still failing: %@", stamp, outcome.detail)
        case .notFound:
            annotation.agentNote = L("Re-check %@: %@", stamp, outcome.detail)
        case .manual:
            annotation.agentNote = L("Re-check %@: manual review needed", stamp)
        }
        return await applyReviewChange(.annotation(annotation, pageID: pageID, newPage: nil, image: nil))
    }

    /// Applies the user-confirmed subset of a re-check.
    @discardableResult
    func recordVerificationResults(_ outcomes: [ReviewVerification.Outcome], at date: Date = Date()) async -> Bool {
        guard !outcomes.isEmpty else { return true }
        guard await finishReviewEditing() else { return false }
        for outcome in outcomes {
            guard await recordVerification(outcome, at: date) else { return false }
        }
        let verified = outcomes.filter { $0.verdict == .passed }.count
        status = L("Re-check applied: %@ of %@ annotations verified", verified, outcomes.count)
        return true
    }
}
#endif
