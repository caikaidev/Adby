import Foundation

/// Prepares the text and inline-image selection for sending a design review to an
/// ACP agent. Pure data: the app writes review.md/review.json/images and renders
/// the PNGs, then hands the candidates here so the selection stays testable.
public enum ReviewAgentPrompt {
    /// One annotation crop that can be attached as an inline image block.
    public struct ImageCandidate: Equatable, Sendable {
        public var number: Int
        /// File name inside `images/`, e.g. `ann-3.png`.
        public var name: String
        public var png: Data
        public var status: DesignReview.Status

        public init(number: Int, name: String, png: Data, status: DesignReview.Status = .pending) {
            self.number = number; self.name = name; self.png = png; self.status = status
        }
    }

    public struct Options: Sendable, Equatable {
        public var includeImages: Bool
        public var maxImages: Int
        /// Budget for the raw PNG bytes of all inline images. ACP transports them
        /// as base64, so this stays below the per-attachment 8 MiB limit.
        public var maxImageBytes: Int

        public init(includeImages: Bool = true, maxImages: Int = 6, maxImageBytes: Int = 6 * 1024 * 1024) {
            self.includeImages = includeImages; self.maxImages = maxImages; self.maxImageBytes = maxImageBytes
        }
    }

    public struct Package: Equatable, Sendable {
        public var markdown: String
        public var images: [ImageCandidate]
        /// Images left out by the count/byte budget; they stay in `images/`.
        public var skippedImageCount: Int

        public init(markdown: String, images: [ImageCandidate], skippedImageCount: Int) {
            self.markdown = markdown; self.images = images; self.skippedImageCount = skippedImageCount
        }
    }

    /// Pending issues go first (the agent's actual work), then fixed ones that
    /// still need re-checking; verified/won't-fix images are only attached when
    /// there is room left.
    static func priority(_ status: DesignReview.Status) -> Int {
        switch status {
        case .pending: return 0
        case .fixed: return 1
        case .verified: return 2
        case .wontfix: return 3
        }
    }

    public static func package(
        markdown: String,
        candidates: [ImageCandidate],
        options: Options = Options()
    ) -> Package {
        guard options.includeImages, options.maxImages > 0 else {
            return Package(markdown: markdown, images: [], skippedImageCount: candidates.count)
        }
        let ordered = candidates.enumerated().sorted { lhs, rhs in
            let lp = priority(lhs.element.status), rp = priority(rhs.element.status)
            if lp != rp { return lp < rp }
            if lhs.element.number != rhs.element.number { return lhs.element.number < rhs.element.number }
            return lhs.offset < rhs.offset
        }.map { $0.element }

        var selected: [ImageCandidate] = []
        var bytes = 0
        for candidate in ordered {
            guard selected.count < options.maxImages,
                  bytes + candidate.png.count <= options.maxImageBytes else { continue }
            selected.append(candidate)
            bytes += candidate.png.count
        }
        return Package(
            markdown: markdown,
            images: selected,
            skippedImageCount: candidates.count - selected.count
        )
    }

    /// Prompt text: the review Markdown, prefixed with a note when images were
    /// left out of the inline budget so the agent still reads them from `images/`.
    public static func composerText(_ package: Package) -> String {
        guard package.skippedImageCount > 0 else { return package.markdown }
        let note = package.images.isEmpty
            ? L("All %@ annotation images are in images/ next to review.md.", package.skippedImageCount)
            : L("%@ annotation images are attached inline; %@ more are in images/ next to review.md.",
                package.images.count, package.skippedImageCount)
        return note + "\n\n" + package.markdown
    }

    /// A session copy that contains only one page with one annotation, so the
    /// existing Markdown/JSON exporters can build a focused single-issue prompt.
    /// The annotation keeps its original session-wide number.
    public static func singleAnnotationSession(_ session: DesignReview.Session, annotationID: String) -> DesignReview.Session? {
        guard let at = session.indexPath(of: annotationID) else { return nil }
        var copy = session
        var page = session.pages[at.page]
        page.annotations = [page.annotations[at.item]]
        copy.pages = [page]
        return copy
    }
}
