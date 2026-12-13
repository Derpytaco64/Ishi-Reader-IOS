import Foundation
import ReadiumShared

/// What ``PositionDisplayMode/custom`` puts at each of the footer's three cells. Any of them may
/// be nil, meaning nothing is drawn there at all.
public struct PositionSlotTexts: Equatable, Sendable {

    public var left: String?
    public var center: String?
    public var right: String?

    public init(left: String? = nil, center: String? = nil, right: String? = nil) {
        self.left = left
        self.center = center
        self.right = right
    }

    public var isEmpty: Bool {
        left == nil && center == nil && right == nil
    }

    public func text(at slot: PositionSlot) -> String? {
        switch slot {
        case .off: return nil
        case .left: return left
        case .center: return center
        case .right: return right
        }
    }
}

/// Turns a locator and a page count into the strings the reader's footer shows.
///
/// A port of the four free functions `ReaderActivity.kt` keeps for this. Pulled out into its own
/// type rather than living on the view because every interesting decision here is arithmetic
/// about which of two disagreeing measures to trust, and that is worth testing without a
/// navigator -- which is also the only way this project *can* test it.
public enum ReaderPositionDisplay {

    /// Joins two facts that share a slot, and separates a page from a percent when the reader has
    /// asked for a middot instead of parentheses.
    static let separator = " · "

    // MARK: - Fractions

    /// The layout-aware page/total fraction, falling back to the coarse `positions()`-derived one
    /// when a real page count is not available yet.
    ///
    /// Fine for a footer label that will be replaced in a moment; wrong to persist as though it
    /// were exact, which is what ``exactPageFraction(pageCount:locator:)`` is for. Nil when
    /// neither measure is available.
    public static func pageFraction(
        locator: Locator,
        totalPositions: Int?,
        pageCount: DynamicPageCount?
    ) -> Double? {
        let page = pageCount?.currentPage ?? locator.locations.position
        let total = pageCount?.totalPages ?? totalPositions
        guard let page, let total, total > 0 else { return nil }
        return Double(page) / Double(total)
    }

    /// The strict counterpart to ``pageFraction(locator:totalPositions:pageCount:)``: nil unless a
    /// finished sweep supplies a real page and total, never the coarse fallback.
    ///
    /// This is the one that gets persisted, so that a coarse figure is never cached as though it
    /// were the page-accurate one -- it would then sit there indistinguishable from
    /// `totalProgression` until some later locator change happened to fire after the sweep
    /// finished.
    ///
    /// Derives the page from `locator` through ``DynamicPageCount/page(for:)`` rather than reading
    /// ``DynamicPageCount/currentPage``. That counter is updated from the viewport callback, whose
    /// ordering against the locator change that triggers a save is not guaranteed -- and if it
    /// consistently landed second, *every* save would cache the previous page's fraction. A
    /// permanent one-page disagreement between the footer and the library screen, not an
    /// occasional race. Resolving from the locator ties the fraction to the position being saved.
    public static func exactPageFraction(
        pageCount: DynamicPageCount?,
        locator: Locator
    ) -> Double? {
        guard
            let pageCount,
            let page = pageCount.page(for: locator),
            let total = pageCount.totalPages,
            total > 0
        else {
            return nil
        }
        return Double(page) / Double(total)
    }

    // MARK: - Single-string modes

    /// The footer's text for every mode but ``PositionDisplayMode/custom``, or nil when there is
    /// nothing to show yet.
    ///
    /// **Why `percent` and `pagePercent` measure progress differently.**
    /// ``PositionDisplayMode/percent``, shown alone, uses the locator's own `totalProgression` --
    /// the same coarse chunk-based measure the library screen falls back to -- so the two agree
    /// when no page count exists at all. But ``PositionDisplayMode/pagePercent`` derives its
    /// percent from the *same* page/total fraction as the number beside it. The two measures
    /// genuinely disagree, because chunk density and real page density vary from chapter to
    /// chapter, and "206 of 272 (67.3%)" -- two numbers that do not agree with each other --
    /// reads as broken even though each is correct for what it measures.
    public static func text(
        mode: PositionDisplayMode,
        locator: Locator?,
        totalPositions: Int?,
        pageCount: DynamicPageCount?
    ) -> String? {
        guard mode != .off, let locator else { return nil }

        let page = pageCount?.currentPage ?? locator.locations.position
        let total = pageCount?.totalPages ?? totalPositions
        let pageText: String? = {
            guard let page, let total else { return nil }
            return "\(page) of \(total)"
        }()
        let totalProgression = locator.locations.totalProgression

        switch mode {
        case .off:
            return nil

        case .page:
            return pageText

        case .percent:
            return totalProgression.map(formatPercent)

        case .pagePercent:
            let fraction = pageFraction(
                locator: locator,
                totalPositions: totalPositions,
                pageCount: pageCount
            )
            return join(pageText, percent: (fraction ?? totalProgression).map(formatPercent))

        case .chapterPagePercent:
            let chapterText: String? = {
                guard
                    let chapterPage = pageCount?.currentChapterPage,
                    let chapterTotal = pageCount?.currentChapterTotalPages
                else {
                    return nil
                }
                return "\(chapterPage) of \(chapterTotal)"
            }()
            return join(chapterText, percent: totalProgression.map(formatPercent))

        case .custom:
            // Not a single string at all -- the footer calls
            // ``slotTexts(settings:locator:totalPositions:pageCount:suppressPageCounts:)`` for
            // this one. Nil rather than a trap so the footer can keep calling this
            // unconditionally and simply get nothing for the mode it does not drive from here.
            return nil
        }
    }

    /// "206 of 272 (67.3%)", or whichever half exists.
    private static func join(_ pageText: String?, percent: String?) -> String? {
        switch (pageText, percent) {
        case let (page?, percent?): return "\(page) (\(percent))"
        case let (page?, nil): return page
        case let (nil, percent?): return percent
        case (nil, nil): return nil
        }
    }

    // MARK: - Custom mode

    /// Distributes the footer's three facts into its three cells per the reader's own slot
    /// choices.
    ///
    /// Unlike the preset modes, the percent here is *always* derived from the same page/total
    /// fraction the page numbers are -- even when the book-page slot is off and there is nothing
    /// on screen to contradict it. That is deliberate (and was asked for on the Android side):
    /// toggling a slot on or off should never shift the percentage itself. The preset modes keep
    /// their own split; see ``text(mode:locator:totalPositions:pageCount:)``.
    ///
    /// `suppressPageCounts` blanks the two page facts without touching the percent, for while the
    /// sweep is still measuring and the only page number available is the coarse one. The percent
    /// keeps showing through the sweep -- it has a meaningful coarse value, and the alternative is
    /// an empty bar -- so it can shift slightly when real counts land. That is the same drift the
    /// library screen already shows before a sweep finishes.
    ///
    /// The two page facts are formatted differently on purpose: "4/12" for the chapter, "206 of
    /// 272" for the book. As bare "x of y" pairs in opposite corners there would be no way to
    /// tell which was which.
    public static func slotTexts(
        settings: ReaderSettings,
        locator: Locator?,
        totalPositions: Int?,
        pageCount: DynamicPageCount?,
        suppressPageCounts: Bool
    ) -> PositionSlotTexts {
        guard let locator else { return PositionSlotTexts() }

        let fraction = pageFraction(
            locator: locator,
            totalPositions: totalPositions,
            pageCount: pageCount
        )
        let percentText = (fraction ?? locator.locations.totalProgression).map(formatPercent)

        let page = pageCount?.currentPage ?? locator.locations.position
        let total = pageCount?.totalPages ?? totalPositions
        let bookPageText: String? = {
            guard !suppressPageCounts, let page, let total else { return nil }
            return "\(page) of \(total)"
        }()

        let chapterPageText: String? = {
            guard
                !suppressPageCounts,
                let chapterPage = pageCount?.currentChapterPage,
                let chapterTotal = pageCount?.currentChapterTotalPages
            else {
                return nil
            }
            return "\(chapterPage)/\(chapterTotal)"
        }()

        // Page facts first, percent last, so a slot holding a page and the percent reads the way
        // `pagePercent` always has rather than inverting it.
        let pieces: [(PositionSlot, String?)] = [
            (settings.positionBookPageSlot, bookPageText),
            (settings.positionChapterPageSlot, chapterPageText),
        ]

        func text(for slot: PositionSlot) -> String? {
            let pages = pieces
                .filter { $0.0 == slot }
                .compactMap(\.1)
                .joined(separator: separator)
            let percent = settings.positionPercentSlot == slot ? percentText : nil

            guard !pages.isEmpty else { return percent }
            guard let percent else { return pages }

            // Parentheses belong to the percent alone -- they read as "and here is that as a
            // percentage", which is nonsense wrapped around a page number. So two page facts
            // sharing a slot always use the separator, whatever this toggle says.
            return settings.positionSlotsUseMiddot
                ? pages + separator + percent
                : "\(pages) (\(percent))"
        }

        // A fact whose slot is `.off` matches none of the three real cells, so it is simply never
        // placed.
        return PositionSlotTexts(
            left: text(for: .left),
            center: text(for: .center),
            right: text(for: .right)
        )
    }

    // MARK: - The scrub bar

    /// Which of the book's positions a scrub fraction lands on.
    ///
    /// Navigation by scrub stays on the coarse `positions()` list rather than on real pages, and
    /// deliberately: those locators are concrete and already resolved, where a real page number
    /// would have to be turned back into one. The *label* beside the slider is the part that uses
    /// real pages -- see ``scrubPercentFraction(sliderValue:draggingTo:pageCount:)``.
    public static func positionIndex(for fraction: Double, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let index = Int((min(max(fraction, 0), 1) * Double(count - 1)).rounded())
        return min(max(index, 0), count - 1)
    }

    /// The percentage shown beside the scrub bar.
    ///
    /// Prefers the same page-based figure the footer and the library screen show, so that dragging
    /// the slider never produces a number that disagrees with the one just above it. Falls back to
    /// the slider's own position -- which is `totalProgression` -- when there is no page count to
    /// do better with.
    ///
    /// `locator` is the position being dragged *to*, and is nil when the reader is not dragging:
    /// mid-drag there is no viewport report to update the live page from, since nothing has
    /// navigated yet, so the previewed page has to be resolved from the locator the release would
    /// land on. Letting it fall back to the live page instead would freeze the number at wherever
    /// the reader started dragging from.
    public static func scrubPercentFraction(
        sliderValue: Double,
        draggingTo locator: Locator?,
        pageCount: DynamicPageCount?
    ) -> Double {
        guard let pageCount, let total = pageCount.totalPages, total > 0 else { return sliderValue }

        let page: Int?
        if let locator {
            page = pageCount.page(for: locator)
        } else {
            page = pageCount.currentPage
        }

        guard let page else { return sliderValue }
        return Double(page) / Double(total)
    }

    // MARK: - Waiting for the sweep

    /// Whether the footer should show a spinner in place of a page number because the sweep is
    /// still measuring this book at these settings.
    ///
    /// The alternative -- quietly showing the coarse `positions()` page while the real one is
    /// computed -- means the number the reader is looking at jumps once, by an arbitrary amount,
    /// for no reason they can see. A spinner says "not yet", which is true.
    ///
    /// ``PositionDisplayMode/percent`` never waits: it needs no page count.
    /// ``PositionDisplayMode/custom`` waits only if one of its two page slots is actually on --
    /// its percent cell keeps rendering through the sweep either way.
    public static func isPageCountLoading(
        mode: PositionDisplayMode,
        settings: ReaderSettings,
        locator: Locator?,
        pageCount: DynamicPageCount?
    ) -> Bool {
        guard pageCount?.isLoading == true, locator != nil, mode.needsPageCount else {
            return false
        }
        guard mode == .custom else { return true }
        return settings.positionBookPageSlot != .off || settings.positionChapterPageSlot != .off
    }
}
