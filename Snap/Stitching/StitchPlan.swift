import Foundation

/// The editable recipe for a long screenshot.
///
/// The plan is deliberately kept as plain numbers rather than baked pixels so the
/// preview can re-render instantly while the user drags a seam.
struct StitchPlan {
    /// One join per screenshot after the first.
    struct Join: Identifiable {
        let id = UUID()
        /// Rows of genuinely new content this screenshot contributes. Editable.
        var advance: Int
        /// What the matcher proposed, kept so the user can reset a manual tweak.
        let automaticAdvance: Int
        /// False when no overlap was found and the frames are simply butted
        /// together — the case most likely to need a manual fix.
        let matched: Bool
        /// Match strength, 0...1. Only meaningful when `matched`.
        let score: Double
        /// Upper bound: a screenshot cannot contribute more than its scrolling band.
        let maximumAdvance: Int
        /// Rows trimmed from the END of the scrolling band of the frame ABOVE this
        /// seam (frame `index`). Moves the seam up without changing the lower frame.
        var trimAbove: Int = 0
        /// Upper bound for trimming the frame above this seam.
        let maximumTrimAbove: Int = 0

        var isEdited: Bool { advance != automaticAdvance || trimAbove != 0 }
    }

    var sticky: StickyRegionDetector.Regions
    var joins: [Join]
    let frameCount: Int
    let frameWidth: Int
    /// Height of each frame; heights may differ, only widths must match.
    let frameHeights: [Int]

    /// Height of the FIRST frame's scrolling band (frame minus frozen chrome).
    /// The first frame contributes its whole band, so the output starts with it.
    var contentHeight: Int { firstContentHeight }

    private var firstContentHeight: Int {
        guard let h = frameHeights.first else { return 0 }
        return h - sticky.top - sticky.bottom
    }

    /// Scrolling-band height of a given frame.
    func contentHeight(ofFrame index: Int) -> Int {
        guard frameHeights.indices.contains(index) else { return firstContentHeight }
        return frameHeights[index] - sticky.top - sticky.bottom
    }

    var totalHeight: Int {
        let added = joins.reduce(0) { $0 + $1.advance }
        let trimmed = joins.reduce(0) { $0 + $1.trimAbove }
        return sticky.top + firstContentHeight + added - trimmed + sticky.bottom
    }

    var hasUnmatchedJoins: Bool { joins.contains { !$0.matched } }

    /// Output row where the given join's appended content begins — i.e. the
    /// visible seam where the previous screenshot's tail meets the next one's head.
    ///
    /// Note this position does *not* move while that join's own advance is being
    /// dragged: changing how much frame `index + 1` contributes only extends the
    /// image below the seam. That is what lets the preview keep the seam pinned
    /// steadily on screen during an adjustment.
    func seamRow(atJoinIndex index: Int) -> Int {
        var row = sticky.top + firstContentHeight
        let upTo = min(max(index, 0), joins.count)
        for i in 0..<upTo {
            row += joins[i].advance
            row -= joins[i].trimAbove
        }
        // 当前接缝上方那张图被裁掉的部分，也把接缝线向上移。
        if joins.indices.contains(index) { row -= joins[index].trimAbove }
        return row
    }
}

enum StitchEngine {
    /// Aligns every consecutive pair. This is the expensive step, and it does not
    /// depend on the frozen bands, so callers compute it once and reuse it while
    /// the user adjusts things.
    static func align(frames: [FrameBitmap]) -> [OverlapMatcher.Alignment?] {
        zip(frames, frames.dropFirst()).map { OverlapMatcher.align(reference: $0, next: $1) }
    }

    static func makePlan(
        frames: [FrameBitmap],
        alignments: [OverlapMatcher.Alignment?],
        detectSticky: Bool
    ) -> StitchPlan? {
        guard let first = frames.first else { return nil }
        // 只要求宽度一致；高度可不同。
        guard frames.allSatisfy({ $0.width == first.width }) else { return nil }

        let sticky = detectSticky
            ? StickyRegionDetector.detect(frames: frames, alignments: alignments)
            : .none
        let frameHeights = frames.map { $0.height }

        return StitchPlan(
            sticky: sticky,
            joins: makeJoins(alignments: alignments, frameHeights: frameHeights, sticky: sticky),
            frameCount: frames.count,
            frameWidth: first.width,
            frameHeights: frameHeights
        )
    }

    /// Rebuilds the joins for a given content band, e.g. after the user adjusts
    /// the frozen regions. Cheap: the alignment work is already done.
    static func makeJoins(
        alignments: [OverlapMatcher.Alignment?],
        frameHeights: [Int],
        sticky: StickyRegionDetector.Regions
    ) -> [StitchPlan.Join] {
        alignments.enumerated().map { index, alignment in
            // join[i] 对应帧 i+1 贡献的新增内容，其上限是该帧自己的内容带高度。
            let frameIndex = index + 1
            let bandHeight: Int
            if frameHeights.indices.contains(frameIndex) {
                bandHeight = max(0, frameHeights[frameIndex] - sticky.top - sticky.bottom)
            } else if let first = frameHeights.first {
                bandHeight = max(0, first - sticky.top - sticky.bottom)
            } else {
                bandHeight = 0
            }
            // trimAbove 作用于接缝上方那张图（帧 index）的内容带。
            let aboveIndex = index
            let aboveBand: Int
            if frameHeights.indices.contains(aboveIndex) {
                aboveBand = max(0, frameHeights[aboveIndex] - sticky.top - sticky.bottom)
            } else {
                aboveBand = bandHeight
            }

            // An offset larger than the band means the frames share nothing
            // usable, so treat it as no overlap rather than clamping it into a
            // fake alignment.
            if let alignment, alignment.offset <= bandHeight {
                return StitchPlan.Join(
                    advance: alignment.offset,
                    automaticAdvance: alignment.offset,
                    matched: true,
                    score: alignment.score,
                    maximumAdvance: bandHeight,
                    trimAbove: 0,
                    maximumTrimAbove: aboveBand
                )
            }
            // No overlap: contribute this frame's full band, chrome excluded.
            return StitchPlan.Join(
                advance: bandHeight,
                automaticAdvance: bandHeight,
                matched: false,
                score: 0,
                maximumAdvance: bandHeight,
                trimAbove: 0,
                maximumTrimAbove: aboveBand
            )
        }
    }
}
