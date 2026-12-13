import XCTest
import ReadiumShared
@testable import IshiReader

/// Covers the footer's arithmetic: which of two disagreeing progress measures each mode trusts,
/// and how the custom mode's three facts land in three cells.
final class ReaderPositionDisplayTests: XCTestCase {

    // MARK: - Helpers

    private func locator(
        _ href: String = "/chapter1.xhtml",
        progression: Double? = nil,
        position: Int? = nil,
        totalProgression: Double? = nil
    ) -> Locator {
        Locator(
            href: AnyURL(string: href)!,
            mediaType: .xhtml,
            locations: Locator.Locations(
                progression: progression,
                totalProgression: totalProgression,
                position: position
            )
        )
    }

    private func counted(
        page: Int? = nil,
        total: Int? = nil,
        chapterPage: Int? = nil,
        chapterTotal: Int? = nil,
        isLoading: Bool = false,
        starts: [String: Int] = [:],
        counts: [String: Int] = [:]
    ) -> DynamicPageCount {
        DynamicPageCount(
            isLoading: isLoading,
            currentPage: page,
            totalPages: total,
            resourceStartPages: starts,
            resourcePageCounts: counts,
            currentChapterPage: chapterPage,
            currentChapterTotalPages: chapterTotal
        )
    }

    // MARK: - pageFraction

    func testPageFractionPrefersTheMeasuredCount() throws {
        let fraction = ReaderPositionDisplay.pageFraction(
            locator: locator(position: 9, totalProgression: 0.5),
            totalPositions: 100,
            pageCount: counted(page: 50, total: 200)
        )
        XCTAssertEqual(try XCTUnwrap(fraction), 0.25, accuracy: 1e-9)
    }

    func testPageFractionFallsBackToTheCoarseCount() throws {
        let fraction = ReaderPositionDisplay.pageFraction(
            locator: locator(position: 25),
            totalPositions: 100,
            pageCount: nil
        )
        XCTAssertEqual(try XCTUnwrap(fraction), 0.25, accuracy: 1e-9)
    }

    func testPageFractionIsNilWithNeitherMeasure() {
        XCTAssertNil(ReaderPositionDisplay.pageFraction(
            locator: locator(),
            totalPositions: nil,
            pageCount: nil
        ))
    }

    /// A book whose total came back as zero must not divide by it.
    func testPageFractionIsNilForAZeroTotal() {
        XCTAssertNil(ReaderPositionDisplay.pageFraction(
            locator: locator(position: 1),
            totalPositions: 0,
            pageCount: nil
        ))
    }

    // MARK: - exactPageFraction

    func testExactPageFractionNeedsAMeasuredCount() {
        XCTAssertNil(ReaderPositionDisplay.exactPageFraction(
            pageCount: nil,
            locator: locator(position: 5)
        ))
    }

    /// The strict one refuses the coarse fallback that `pageFraction` accepts: a count that has
    /// not measured this resource yet yields nothing rather than a guess.
    func testExactPageFractionRefusesAnUnmeasuredResource() {
        XCTAssertNil(ReaderPositionDisplay.exactPageFraction(
            pageCount: counted(page: 7, total: 100),
            locator: locator("/chapter2.xhtml", position: 7)
        ))
    }

    /// The reason `exactPageFraction` resolves the page from the locator rather than reading
    /// `currentPage`: the two are updated from different callbacks whose order is not guaranteed,
    /// and trusting the counter would cache the previous page's fraction on every save.
    func testExactPageFractionIgnoresTheLiveCounter() throws {
        let href = "/chapter1.xhtml"
        let fraction = ReaderPositionDisplay.exactPageFraction(
            pageCount: counted(
                page: 1,                       // stale: the viewport callback has not caught up
                total: 100,
                starts: [href: 41],
                counts: [href: 10]
            ),
            locator: locator(href, progression: 0)
        )
        XCTAssertEqual(try XCTUnwrap(fraction), 0.41, accuracy: 1e-9)
    }

    func testExactPageFractionPlacesALocatorWithinItsChapter() throws {
        let href = "/chapter1.xhtml"
        let fraction = ReaderPositionDisplay.exactPageFraction(
            pageCount: counted(total: 100, starts: [href: 41], counts: [href: 11]),
            locator: locator(href, progression: 1)
        )
        // 41 + round(1.0 * 10) = 51
        XCTAssertEqual(try XCTUnwrap(fraction), 0.51, accuracy: 1e-9)
    }

    // MARK: - Single-string modes

    func testOffShowsNothing() {
        XCTAssertNil(ReaderPositionDisplay.text(
            mode: .off,
            locator: locator(position: 5, totalProgression: 0.5),
            totalPositions: 100,
            pageCount: nil
        ))
    }

    func testNothingShowsBeforeThereIsALocator() {
        for mode in PositionDisplayMode.allCases {
            XCTAssertNil(
                ReaderPositionDisplay.text(
                    mode: mode,
                    locator: nil,
                    totalPositions: 100,
                    pageCount: counted(page: 5, total: 100)
                ),
                "\(mode) rendered something with no locator"
            )
        }
    }

    func testPageMode() {
        XCTAssertEqual(
            ReaderPositionDisplay.text(
                mode: .page,
                locator: locator(),
                totalPositions: nil,
                pageCount: counted(page: 206, total: 272)
            ),
            "206 of 272"
        )
    }

    func testPageModeUsesTheCoarsePositionUntilTheSweepLands() {
        XCTAssertEqual(
            ReaderPositionDisplay.text(
                mode: .page,
                locator: locator(position: 8),
                totalPositions: 100,
                pageCount: nil
            ),
            "8 of 100"
        )
    }

    func testPageModeShowsNothingWithoutATotal() {
        XCTAssertNil(ReaderPositionDisplay.text(
            mode: .page,
            locator: locator(position: 8),
            totalPositions: nil,
            pageCount: nil
        ))
    }

    /// Percent alone stays on `totalProgression`, so it agrees with the library screen when no
    /// page count exists at all.
    func testPercentModeUsesTotalProgression() {
        XCTAssertEqual(
            ReaderPositionDisplay.text(
                mode: .percent,
                locator: locator(position: 50, totalProgression: 0.673),
                totalPositions: 100,
                pageCount: counted(page: 206, total: 272)
            ),
            "67.3%"
        )
    }

    func testPercentModeShowsNothingWithoutProgression() {
        XCTAssertNil(ReaderPositionDisplay.text(
            mode: .percent,
            locator: locator(position: 50),
            totalPositions: 100,
            pageCount: nil
        ))
    }

    /// The decisive one. A percent shown beside a page number is derived from that page number,
    /// not from `totalProgression` -- the two genuinely disagree, and two numbers side by side
    /// that contradict each other read as a bug even though each is correct for what it measures.
    func testPagePercentDerivesItsPercentFromThePagesBesideIt() {
        XCTAssertEqual(
            ReaderPositionDisplay.text(
                mode: .pagePercent,
                locator: locator(totalProgression: 0.42),
                totalPositions: nil,
                pageCount: counted(page: 206, total: 272)
            ),
            "206 of 272 (75.7%)"
        )
    }

    func testPagePercentFallsBackToProgressionWithNoPages() {
        XCTAssertEqual(
            ReaderPositionDisplay.text(
                mode: .pagePercent,
                locator: locator(totalProgression: 0.42),
                totalPositions: nil,
                pageCount: nil
            ),
            "42.0%"
        )
    }

    /// With no `totalProgression` at all, `pagePercent` still shows a percent -- it never
    /// needed one, having derived it from the pages.
    func testPagePercentNeedsNoProgressionOfItsOwn() {
        XCTAssertEqual(
            ReaderPositionDisplay.text(
                mode: .pagePercent,
                locator: locator(),
                totalPositions: nil,
                pageCount: counted(page: 206, total: 272)
            ),
            "206 of 272 (75.7%)"
        )
    }

    func testPagePercentShowsNothingWithNeither() {
        XCTAssertNil(ReaderPositionDisplay.text(
            mode: .pagePercent,
            locator: locator(),
            totalPositions: nil,
            pageCount: nil
        ))
    }

    /// The chapter mode's percent is the book-wide `totalProgression`, deliberately: the page
    /// numbers next to it count a chapter, so a percent derived from them would read as "75.7%
    /// through this chapter" while meaning something else entirely.
    func testChapterPagePercentKeepsTheBookWidePercent() {
        XCTAssertEqual(
            ReaderPositionDisplay.text(
                mode: .chapterPagePercent,
                locator: locator(totalProgression: 0.673),
                totalPositions: nil,
                pageCount: counted(page: 206, total: 272, chapterPage: 4, chapterTotal: 12)
            ),
            "4 of 12 (67.3%)"
        )
    }

    func testChapterPagePercentShowsThePercentAloneWithoutChapterPages() {
        XCTAssertEqual(
            ReaderPositionDisplay.text(
                mode: .chapterPagePercent,
                locator: locator(totalProgression: 0.5),
                totalPositions: 100,
                pageCount: counted(page: 50, total: 100)
            ),
            "50.0%"
        )
    }

    /// The custom mode is not a single string; the footer calls `slotTexts` for it. Nil here so
    /// the footer can call this unconditionally.
    func testCustomModeRendersNoSingleString() {
        XCTAssertNil(ReaderPositionDisplay.text(
            mode: .custom,
            locator: locator(position: 5, totalProgression: 0.5),
            totalPositions: 100,
            pageCount: counted(page: 5, total: 100)
        ))
    }

    // MARK: - Custom mode

    func testSlotsAreEmptyBeforeThereIsALocator() {
        let slots = ReaderPositionDisplay.slotTexts(
            settings: ReaderSettings(),
            locator: nil,
            totalPositions: 100,
            pageCount: counted(page: 5, total: 100),
            suppressPageCounts: false
        )
        XCTAssertTrue(slots.isEmpty)
    }

    /// The default arrangement: book page and percent together in the centre, chapter page right.
    func testDefaultSlotArrangement() {
        let slots = ReaderPositionDisplay.slotTexts(
            settings: ReaderSettings(),
            locator: locator(totalProgression: 0.42),
            totalPositions: nil,
            pageCount: counted(page: 206, total: 272, chapterPage: 4, chapterTotal: 12),
            suppressPageCounts: false
        )
        XCTAssertNil(slots.left)
        XCTAssertEqual(slots.center, "206 of 272 (75.7%)")
        XCTAssertEqual(slots.right, "4/12")
        XCTAssertFalse(slots.isEmpty)
    }

    func testMiddotReplacesTheParentheses() {
        var settings = ReaderSettings()
        settings.positionSlotsUseMiddot = true
        let slots = ReaderPositionDisplay.slotTexts(
            settings: settings,
            locator: locator(),
            totalPositions: nil,
            pageCount: counted(page: 206, total: 272),
            suppressPageCounts: false
        )
        XCTAssertEqual(slots.center, "206 of 272 · 75.7%")
    }

    /// Parentheses belong to the percent alone -- wrapped around a page number they claim
    /// something false -- so two page facts sharing a slot always use the separator.
    func testTwoPageFactsSharingASlotAlwaysUseTheSeparator() {
        var settings = ReaderSettings()
        settings.positionChapterPageSlot = .center
        settings.positionPercentSlot = .off
        settings.positionSlotsUseMiddot = false
        let slots = ReaderPositionDisplay.slotTexts(
            settings: settings,
            locator: locator(),
            totalPositions: nil,
            pageCount: counted(page: 206, total: 272, chapterPage: 4, chapterTotal: 12),
            suppressPageCounts: false
        )
        XCTAssertEqual(slots.center, "206 of 272 · 4/12")
    }

    func testAllThreeFactsCanShareOneSlot() {
        var settings = ReaderSettings()
        settings.positionChapterPageSlot = .center
        let slots = ReaderPositionDisplay.slotTexts(
            settings: settings,
            locator: locator(),
            totalPositions: nil,
            pageCount: counted(page: 206, total: 272, chapterPage: 4, chapterTotal: 12),
            suppressPageCounts: false
        )
        XCTAssertEqual(slots.center, "206 of 272 · 4/12 (75.7%)")
        XCTAssertNil(slots.right)
    }

    func testEachFactCanBeTurnedOffOnItsOwn() {
        var settings = ReaderSettings()
        settings.positionPercentSlot = .off
        settings.positionBookPageSlot = .off
        settings.positionChapterPageSlot = .left
        let slots = ReaderPositionDisplay.slotTexts(
            settings: settings,
            locator: locator(totalProgression: 0.5),
            totalPositions: nil,
            pageCount: counted(page: 206, total: 272, chapterPage: 4, chapterTotal: 12),
            suppressPageCounts: false
        )
        XCTAssertEqual(slots.left, "4/12")
        XCTAssertNil(slots.center)
        XCTAssertNil(slots.right)
    }

    func testEveryFactOffLeavesAnEmptyBar() {
        var settings = ReaderSettings()
        settings.positionPercentSlot = .off
        settings.positionBookPageSlot = .off
        settings.positionChapterPageSlot = .off
        let slots = ReaderPositionDisplay.slotTexts(
            settings: settings,
            locator: locator(totalProgression: 0.5),
            totalPositions: 100,
            pageCount: counted(page: 50, total: 100, chapterPage: 4, chapterTotal: 12),
            suppressPageCounts: false
        )
        XCTAssertTrue(slots.isEmpty)
    }

    func testFactsCanSitInSeparateCorners() {
        var settings = ReaderSettings()
        settings.positionBookPageSlot = .left
        settings.positionPercentSlot = .center
        settings.positionChapterPageSlot = .right
        let slots = ReaderPositionDisplay.slotTexts(
            settings: settings,
            locator: locator(),
            totalPositions: nil,
            pageCount: counted(page: 206, total: 272, chapterPage: 4, chapterTotal: 12),
            suppressPageCounts: false
        )
        XCTAssertEqual(slots.left, "206 of 272")
        XCTAssertEqual(slots.center, "75.7%")
        XCTAssertEqual(slots.right, "4/12")
    }

    /// Mid-sweep: the page cells go blank, the percent keeps showing. An otherwise-empty bar is
    /// worse than a percent that shifts a little when the real counts land.
    func testSuppressingPageCountsKeepsThePercent() {
        let slots = ReaderPositionDisplay.slotTexts(
            settings: ReaderSettings(),
            locator: locator(position: 50, totalProgression: 0.5),
            totalPositions: 100,
            pageCount: counted(page: 50, total: 100, chapterPage: 4, chapterTotal: 12, isLoading: true),
            suppressPageCounts: true
        )
        XCTAssertNil(slots.left)
        XCTAssertEqual(slots.center, "50.0%")
        XCTAssertNil(slots.right)
    }

    /// The percent is page-derived even with the book page hidden, so that toggling a slot never
    /// moves the percentage. Here the page measure says 75.7% and `totalProgression` says 42%;
    /// with the page cell off, the page measure must still win.
    func testThePercentDoesNotMoveWhenAPageSlotIsTurnedOff() {
        var settings = ReaderSettings()
        settings.positionBookPageSlot = .off
        settings.positionChapterPageSlot = .off
        let slots = ReaderPositionDisplay.slotTexts(
            settings: settings,
            locator: locator(totalProgression: 0.42),
            totalPositions: nil,
            pageCount: counted(page: 206, total: 272),
            suppressPageCounts: false
        )
        XCTAssertEqual(slots.center, "75.7%")
    }

    func testSlotTextLookupMatchesTheCells() {
        let slots = PositionSlotTexts(left: "a", center: "b", right: "c")
        XCTAssertEqual(slots.text(at: .left), "a")
        XCTAssertEqual(slots.text(at: .center), "b")
        XCTAssertEqual(slots.text(at: .right), "c")
        XCTAssertNil(slots.text(at: .off))
    }

    // MARK: - The scrub bar

    func testAScrubAtTheStartLandsOnTheFirstPosition() {
        XCTAssertEqual(ReaderPositionDisplay.positionIndex(for: 0, count: 100), 0)
    }

    func testAScrubAtTheEndLandsOnTheLastPosition() {
        XCTAssertEqual(ReaderPositionDisplay.positionIndex(for: 1, count: 100), 99)
    }

    func testAScrubHalfwayLandsHalfway() {
        XCTAssertEqual(ReaderPositionDisplay.positionIndex(for: 0.5, count: 101), 50)
    }

    func testAScrubInAOnePositionBookHasOnlyOnePlaceToGo() {
        XCTAssertEqual(ReaderPositionDisplay.positionIndex(for: 0.7, count: 1), 0)
    }

    func testAScrubInABookWithNoPositionsGoesNowhere() {
        XCTAssertNil(ReaderPositionDisplay.positionIndex(for: 0.5, count: 0))
    }

    /// A slider cannot report out of range, but a restored value or a rounding error can.
    func testAnOutOfRangeScrubIsClamped() {
        XCTAssertEqual(ReaderPositionDisplay.positionIndex(for: -0.5, count: 10), 0)
        XCTAssertEqual(ReaderPositionDisplay.positionIndex(for: 1.5, count: 10), 9)
    }

    func testTheScrubPercentFallsBackToTheSliderWithNoPageCount() {
        XCTAssertEqual(
            ReaderPositionDisplay.scrubPercentFraction(
                sliderValue: 0.42,
                draggingTo: nil,
                pageCount: nil
            ),
            0.42
        )
    }

    /// Resting, with a measured book: the percentage is the page the reader is on, not the
    /// slider's own `totalProgression` -- so it agrees with the footer directly above it.
    func testTheScrubPercentPrefersTheMeasuredPageWhenResting() {
        XCTAssertEqual(
            ReaderPositionDisplay.scrubPercentFraction(
                sliderValue: 0.42,
                draggingTo: nil,
                pageCount: counted(page: 206, total: 272)
            ),
            206.0 / 272,
            accuracy: 1e-9
        )
    }

    /// Mid-drag the live page is stale -- nothing has navigated, so no viewport report has
    /// arrived -- and the previewed page has to come from the locator the release would land on.
    /// Reading `currentPage` here would freeze the number wherever the drag started.
    func testTheScrubPercentPreviewsTheDraggedToPage() {
        let href = "/chapter9.xhtml"
        XCTAssertEqual(
            ReaderPositionDisplay.scrubPercentFraction(
                sliderValue: 0.42,
                draggingTo: locator(href, progression: 0),
                pageCount: counted(
                    page: 3,                      // stale: where the drag started
                    total: 200,
                    starts: [href: 150],
                    counts: [href: 10]
                )
            ),
            150.0 / 200,
            accuracy: 1e-9
        )
    }

    /// Dragging into a resource the sweep has not measured yet: the slider's own position is the
    /// only answer available, and it is a reasonable one.
    func testTheScrubPercentFallsBackForAnUnmeasuredResource() {
        XCTAssertEqual(
            ReaderPositionDisplay.scrubPercentFraction(
                sliderValue: 0.42,
                draggingTo: locator("/unmeasured.xhtml", progression: 0),
                pageCount: counted(page: 3, total: 200)
            ),
            0.42
        )
    }

    // MARK: - Waiting for the sweep

    func testNothingWaitsWhenNoSweepIsRunning() {
        for mode in PositionDisplayMode.allCases {
            XCTAssertFalse(
                ReaderPositionDisplay.isPageCountLoading(
                    mode: mode,
                    settings: ReaderSettings(),
                    locator: locator(),
                    pageCount: counted(page: 5, total: 100, isLoading: false)
                ),
                "\(mode) waited on a finished count"
            )
        }
    }

    func testPageModesWaitForTheSweep() {
        for mode in [PositionDisplayMode.page, .pagePercent, .chapterPagePercent] {
            XCTAssertTrue(
                ReaderPositionDisplay.isPageCountLoading(
                    mode: mode,
                    settings: ReaderSettings(),
                    locator: locator(),
                    pageCount: counted(isLoading: true)
                ),
                "\(mode) did not wait"
            )
        }
    }

    func testPercentNeverWaits() {
        XCTAssertFalse(ReaderPositionDisplay.isPageCountLoading(
            mode: .percent,
            settings: ReaderSettings(),
            locator: locator(totalProgression: 0.5),
            pageCount: counted(isLoading: true)
        ))
    }

    func testOffNeverWaits() {
        XCTAssertFalse(ReaderPositionDisplay.isPageCountLoading(
            mode: .off,
            settings: ReaderSettings(),
            locator: locator(),
            pageCount: counted(isLoading: true)
        ))
    }

    func testNothingWaitsBeforeThereIsALocator() {
        XCTAssertFalse(ReaderPositionDisplay.isPageCountLoading(
            mode: .page,
            settings: ReaderSettings(),
            locator: nil,
            pageCount: counted(isLoading: true)
        ))
    }

    func testNothingWaitsWithNoCountAtAll() {
        XCTAssertFalse(ReaderPositionDisplay.isPageCountLoading(
            mode: .page,
            settings: ReaderSettings(),
            locator: locator(),
            pageCount: nil
        ))
    }

    func testCustomWaitsOnlyForItsPageSlots() {
        var settings = ReaderSettings()
        settings.positionBookPageSlot = .off
        settings.positionChapterPageSlot = .off
        XCTAssertFalse(
            ReaderPositionDisplay.isPageCountLoading(
                mode: .custom,
                settings: settings,
                locator: locator(),
                pageCount: counted(isLoading: true)
            ),
            "a custom footer showing only a percent should not wait on page counts"
        )

        settings.positionChapterPageSlot = .right
        XCTAssertTrue(ReaderPositionDisplay.isPageCountLoading(
            mode: .custom,
            settings: settings,
            locator: locator(),
            pageCount: counted(isLoading: true)
        ))
    }
}
