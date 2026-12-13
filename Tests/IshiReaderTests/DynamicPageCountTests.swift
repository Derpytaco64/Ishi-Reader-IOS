import XCTest
import ReadiumNavigator
import ReadiumShared
@testable import IshiReader

/// The page-count arithmetic, which is the whole substance of this slice and all of it pinnable
/// without a device.
final class PageGeometryTests: XCTestCase {

    /// The reciprocal relationship, stated as the toolkit's own script produces it: for a
    /// resource `pages` wide, the visible range is one page of `1/pages`.
    func testAPageCountIsTheReciprocalOfTheVisibleWidth() {
        for pages in 1 ... 40 {
            let width = 1 / Double(pages)
            for index in 0 ..< pages {
                let range = (Double(index) * width) ... (Double(index + 1) * width)
                XCTAssertEqual(PageGeometry.pageCount(in: range), pages, "\(pages) pages")
                XCTAssertEqual(PageGeometry.pageIndex(in: range), index, "\(pages) pages")
            }
        }
    }

    /// A resource shorter than the screen: the script reports the whole thing visible, which is
    /// one page and not a division by zero.
    func testAResourceThatFitsOnOneScreenIsOnePage() {
        XCTAssertEqual(PageGeometry.pageCount(in: 0 ... 1), 1)
        XCTAssertEqual(PageGeometry.pageIndex(in: 0 ... 1), 0)
    }

    /// `EPUBReflowableSpreadView.progression(in:)` returns `0 ... 0` for a resource that is not
    /// the one on screen. That is "not measured", not "a one-page chapter" -- treating it as the
    /// latter would write a wrong count into the sweep's results.
    func testAnUnmeasuredRangeIsNil() {
        XCTAssertNil(PageGeometry.pageCount(in: 0 ... 0))
        XCTAssertNil(PageGeometry.pageIndex(in: 0 ... 0))
        XCTAssertNil(PageGeometry.pageCount(in: 0.5 ... 0.5))
    }

    /// The division is never exact in binary, so the rounding has to survive a count whose
    /// reciprocal does not terminate. Seven and three are the usual offenders.
    func testRoundingSurvivesInexactReciprocals() {
        XCTAssertEqual(PageGeometry.pageCount(in: 0.2857142857142857 ... 0.42857142857142855), 7)
        XCTAssertEqual(PageGeometry.pageIndex(in: 0.2857142857142857 ... 0.42857142857142855), 2)
        XCTAssertEqual(PageGeometry.pageCount(in: 0.6666666666666666 ... 1.0), 3)
        XCTAssertEqual(PageGeometry.pageIndex(in: 0.6666666666666666 ... 1.0), 2)
    }

    /// Keys have to agree across a reading-order link and a live locator pointing into it, which
    /// is the mismatch that made Android's footer jump backwards.
    func testTheKeyIgnoresFragmentsAndQueries() throws {
        let plain = try XCTUnwrap(AnyURL(string: "OEBPS/chapter-3.xhtml"))
        let fragment = try XCTUnwrap(AnyURL(string: "OEBPS/chapter-3.xhtml#section-2"))
        let query = try XCTUnwrap(AnyURL(string: "OEBPS/chapter-3.xhtml?v=2"))

        XCTAssertEqual(PageGeometry.key(for: fragment), PageGeometry.key(for: plain))
        XCTAssertEqual(PageGeometry.key(for: query), PageGeometry.key(for: plain))
    }
}

/// The tracker: turning swept counts plus a live viewport into the numbers a footer shows.
@MainActor
final class DynamicPageCountTrackerTests: XCTestCase {

    /// Four chapters of 10, 5, 20 and 1 pages: first pages 1, 11, 16, 36, and 36 pages in all.
    private let hrefs = ["c1.xhtml", "c2.xhtml", "c3.xhtml", "c4.xhtml"]
    private let counts = ["c1.xhtml": 10, "c2.xhtml": 5, "c3.xhtml": 20, "c4.xhtml": 1]

    private func makeTracker() -> DynamicPageCountTracker {
        DynamicPageCountTracker(readingOrder: hrefs.map { Link(href: $0) })
    }

    private func viewport(_ href: String, page index: Int, of pages: Int) -> NavigatorViewport {
        let width = 1 / Double(pages)
        return NavigatorViewport(
            resources: [
                NavigatorViewport.Resource(
                    href: AnyURL(string: href)!,
                    progression: (Double(index) * width) ... (Double(index + 1) * width)
                ),
            ],
            progression: 0 ... 1
        )
    }

    func testItStartsLoadingWithNothingToShow() {
        let tracker = makeTracker()

        XCTAssertTrue(tracker.state.isLoading)
        XCTAssertNil(tracker.state.currentPage)
        XCTAssertNil(tracker.state.totalPages)
        XCTAssertNil(tracker.state.loadingProgress)
    }

    /// A viewport without swept counts cannot produce a book-wide page number, and must not
    /// invent one from the single chapter it can see.
    func testAViewportAloneDoesNotEndLoading() {
        let tracker = makeTracker()

        tracker.viewportDidChange(viewport("c2.xhtml", page: 2, of: 5))

        XCTAssertTrue(tracker.state.isLoading)
        XCTAssertNil(tracker.state.currentPage)
    }

    func testAppliedCountsProduceStartPagesAndATotal() {
        let tracker = makeTracker()

        tracker.apply(countsByHref: counts)

        XCTAssertFalse(tracker.state.isLoading)
        XCTAssertEqual(tracker.state.totalPages, 36)
        XCTAssertEqual(tracker.state.resourceStartPages["c1.xhtml"], 1)
        XCTAssertEqual(tracker.state.resourceStartPages["c2.xhtml"], 11)
        XCTAssertEqual(tracker.state.resourceStartPages["c3.xhtml"], 16)
        XCTAssertEqual(tracker.state.resourceStartPages["c4.xhtml"], 36)
    }

    func testTheCurrentPageCombinesTheChapterStartAndThePageWithinIt() {
        let tracker = makeTracker()
        tracker.apply(countsByHref: counts)

        // Third page of the third chapter, which starts at 16.
        tracker.viewportDidChange(viewport("c3.xhtml", page: 2, of: 20))

        XCTAssertEqual(tracker.state.currentPage, 18)
        XCTAssertEqual(tracker.state.totalPages, 36)
        XCTAssertEqual(tracker.state.currentChapterPage, 3)
        XCTAssertEqual(tracker.state.currentChapterTotalPages, 20)
    }

    /// Order must not matter: the viewport can arrive before the sweep finishes, and usually
    /// does -- the reader is looking at a page while the rest of the book is being measured.
    func testAViewportSeenBeforeTheCountsIsStillUsed() {
        let tracker = makeTracker()

        tracker.viewportDidChange(viewport("c2.xhtml", page: 1, of: 5))
        tracker.apply(countsByHref: counts)

        XCTAssertEqual(tracker.state.currentPage, 12)
        XCTAssertEqual(tracker.state.currentChapterPage, 2)
    }

    /// A live locator's fragment must not stop it matching the reading-order entry.
    func testAViewportHrefWithAFragmentStillMatches() {
        let tracker = makeTracker()
        tracker.apply(countsByHref: counts)

        tracker.viewportDidChange(viewport("c3.xhtml#heading-4", page: 0, of: 20))

        XCTAssertEqual(tracker.state.currentPage, 16)
    }

    /// A hole in the swept counts shifts every page after it, so it is filled rather than
    /// skipped. One chapter being short by a page beats the rest of the book being misnumbered.
    func testAMissingResourceCountsAsOnePage() {
        let tracker = makeTracker()

        tracker.apply(countsByHref: ["c1.xhtml": 10, "c3.xhtml": 20, "c4.xhtml": 1])

        XCTAssertEqual(tracker.state.resourcePageCounts["c2.xhtml"], 1)
        XCTAssertEqual(tracker.state.resourceStartPages["c3.xhtml"], 12)
        XCTAssertEqual(tracker.state.totalPages, 32)
    }

    /// A count for a resource this book does not have -- a cached sweep outliving the file it
    /// measured -- must not reach the total.
    func testCountsForUnknownResourcesAreIgnored() {
        let tracker = makeTracker()

        tracker.apply(countsByHref: counts.merging(["gone.xhtml": 500]) { a, _ in a })

        XCTAssertEqual(tracker.state.totalPages, 36)
        XCTAssertNil(tracker.state.resourceStartPages["gone.xhtml"])
    }

    /// Changing settings has to clear the numbers, not leave the previous layout's on screen
    /// while the new sweep runs.
    func testMarkingLoadingClearsEverything() {
        let tracker = makeTracker()
        tracker.apply(countsByHref: counts)
        tracker.viewportDidChange(viewport("c3.xhtml", page: 2, of: 20))

        tracker.markLoading()

        XCTAssertTrue(tracker.state.isLoading)
        XCTAssertNil(tracker.state.currentPage)
        XCTAssertNil(tracker.state.totalPages)
        XCTAssertTrue(tracker.state.resourceStartPages.isEmpty)
    }

    func testProgressIsReportedWhileLoading() {
        let tracker = makeTracker()

        tracker.reportProgress(completed: 3, total: 12)

        XCTAssertEqual(tracker.state.loadingProgress, 0.25)
    }

    /// A report that lands after the sweep finished must not put a working footer back into
    /// loading -- the last worker's progress can arrive after the results are assembled.
    func testALateProgressReportIsIgnored() {
        let tracker = makeTracker()
        tracker.apply(countsByHref: counts)

        tracker.reportProgress(completed: 2, total: 4)

        XCTAssertFalse(tracker.state.isLoading)
        XCTAssertNil(tracker.state.loadingProgress)
    }

    /// The chapter on screen measures itself, for free, which is one resource the sweep never
    /// has to open.
    func testTheCurrentResourceReportsItsOwnMeasurement() {
        let tracker = makeTracker()
        XCTAssertNil(tracker.measuredCurrentResource)

        tracker.viewportDidChange(viewport("c2.xhtml", page: 3, of: 5))

        let measured = tracker.measuredCurrentResource
        XCTAssertEqual(measured?.href, "c2.xhtml")
        XCTAssertEqual(measured?.pages, 5)
    }

    // MARK: - Placing a locator

    private func locator(_ href: String, progression: Double?) -> Locator {
        Locator(
            href: AnyURL(string: href)!,
            mediaType: .xhtml,
            locations: Locator.Locations(progression: progression)
        )
    }

    /// The point of `page(for:)`: a locator near the end of a long chapter lands near the end of
    /// that chapter's range, not at its start.
    func testALocatorIsPlacedWithinItsChapter() {
        let tracker = makeTracker()
        tracker.apply(countsByHref: counts)
        let state = tracker.state

        // c3 runs 16...35. Its 20 pages are spread across progression 0...1.
        XCTAssertEqual(state.page(for: locator("c3.xhtml", progression: 0)), 16)
        XCTAssertEqual(state.page(for: locator("c3.xhtml", progression: 1)), 35)
        XCTAssertEqual(state.page(for: locator("c3.xhtml", progression: 0.5)), 26)
    }

    func testALocatorWithNoProgressionLandsOnTheChapterStart() {
        let tracker = makeTracker()
        tracker.apply(countsByHref: counts)

        XCTAssertEqual(tracker.state.page(for: locator("c2.xhtml", progression: nil)), 11)
    }

    /// A one-page chapter has nowhere else to go, whatever the progression says.
    func testALocatorInAOnePageChapterIsThatPage() {
        let tracker = makeTracker()
        tracker.apply(countsByHref: counts)

        XCTAssertEqual(tracker.state.page(for: locator("c4.xhtml", progression: 0.9)), 36)
    }

    /// Before the sweep there is no answer, and nil is the answer -- a caller showing "page 1"
    /// for every annotation in the book would be worse than showing none.
    func testALocatorHasNoPageBeforeTheSweep() {
        XCTAssertNil(DynamicPageCount().page(for: locator("c1.xhtml", progression: 0.5)))
    }

    /// A progression outside 0-1, which a malformed stored locator can carry, must clamp rather
    /// than index past the end of the chapter.
    func testAnOutOfRangeProgressionClamps() {
        let tracker = makeTracker()
        tracker.apply(countsByHref: counts)
        let state = tracker.state

        XCTAssertEqual(state.page(for: locator("c3.xhtml", progression: 4.2)), 35)
        XCTAssertEqual(state.page(for: locator("c3.xhtml", progression: -1)), 16)
    }
}
