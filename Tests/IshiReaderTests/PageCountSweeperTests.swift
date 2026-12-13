import XCTest
import ReadiumShared
@testable import IshiReader

/// The sweep's own logic, with the rendering replaced.
///
/// The measurement itself needs a window, a web view and a settled run loop, none of which this
/// project can produce -- so the sweeper takes its measurer as a protocol and everything that has
/// actual logic is checked here: resuming, slicing, checkpointing, progress, and what happens to
/// a resource that will not settle.
@MainActor
final class PageCountSweeperTests: XCTestCase {

    /// Reports a page count per href, or nil for the ones told to fail, and records the order it
    /// was asked in.
    private final class StubMeasurer: ResourceMeasuring {
        var pages: [String: Int]
        var unmeasurable: Set<String>
        private(set) var asked: [String] = []
        /// Awaited before each answer, to hold a worker mid-slice.
        var gate: (@MainActor () async -> Void)?

        init(pages: [String: Int] = [:], unmeasurable: Set<String> = []) {
            self.pages = pages
            self.unmeasurable = unmeasurable
        }

        func measure(_ link: Link) async -> Int? {
            let href = PageGeometry.key(for: link)
            asked.append(href)
            await gate?()
            if unmeasurable.contains(href) { return nil }
            return pages[href]
        }
    }

    private func links(_ count: Int) -> [Link] {
        (1 ... count).map { Link(href: "c\($0).xhtml") }
    }

    private func counts(_ count: Int, pages: Int = 3) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: (1 ... count).map { ("c\($0).xhtml", pages) })
    }

    // MARK: - The basics

    func testAnEmptyBookSweepsToNothing() async {
        let sweeper = PageCountSweeper(readingOrder: [])

        let result = await sweeper.sweep(measurers: [StubMeasurer()])

        XCTAssertTrue(result.isEmpty)
    }

    func testEveryResourceIsMeasured() async {
        let sweeper = PageCountSweeper(readingOrder: links(5))
        let measurer = StubMeasurer(pages: counts(5, pages: 7))

        let result = await sweeper.sweep(measurers: [measurer])

        XCTAssertEqual(result, counts(5, pages: 7))
        XCTAssertEqual(measurer.asked.count, 5)
    }

    /// A resource that will not settle counts as one page. Dropping it would shift every page
    /// after it, which is the worse failure.
    func testAnUnmeasurableResourceCountsAsOnePage() async {
        let sweeper = PageCountSweeper(readingOrder: links(3))
        let measurer = StubMeasurer(
            pages: ["c1.xhtml": 4, "c3.xhtml": 6],
            unmeasurable: ["c2.xhtml"]
        )

        let result = await sweeper.sweep(measurers: [measurer])

        XCTAssertEqual(result, ["c1.xhtml": 4, "c2.xhtml": 1, "c3.xhtml": 6])
    }

    /// A measurer reporting zero or a negative count is a bug somewhere, but it must not produce
    /// a book whose total is lower than its chapter count.
    func testANonPositiveMeasurementIsClampedToOnePage() async {
        let sweeper = PageCountSweeper(readingOrder: links(2))
        let measurer = StubMeasurer(pages: ["c1.xhtml": 0, "c2.xhtml": -3])

        let result = await sweeper.sweep(measurers: [measurer])

        XCTAssertEqual(result, ["c1.xhtml": 1, "c2.xhtml": 1])
    }

    // MARK: - Resuming

    func testAResumedSweepSkipsWhatIsAlreadyMeasured() async {
        let sweeper = PageCountSweeper(readingOrder: links(5))
        let measurer = StubMeasurer(pages: counts(5, pages: 3))

        let result = await sweeper.sweep(
            measurers: [measurer],
            previouslyMeasured: ["c1.xhtml": 9, "c2.xhtml": 9]
        )

        XCTAssertEqual(measurer.asked, ["c3.xhtml", "c4.xhtml", "c5.xhtml"])
        XCTAssertEqual(result["c1.xhtml"], 9, "a resumed count is kept, not re-measured")
        XCTAssertEqual(result["c3.xhtml"], 3)
    }

    /// A checkpoint can outlive the file it measured: a re-downloaded book keeps its manifest
    /// URL, so the cache key still matches while the resources no longer do.
    func testAResumeMapIsFilteredToThisBook() async {
        let sweeper = PageCountSweeper(readingOrder: links(2))
        let measurer = StubMeasurer(pages: counts(2, pages: 4))

        let result = await sweeper.sweep(
            measurers: [measurer],
            previouslyMeasured: ["gone.xhtml": 11, "c1.xhtml": 8]
        )

        XCTAssertNil(result["gone.xhtml"])
        XCTAssertEqual(result, ["c1.xhtml": 8, "c2.xhtml": 4])
    }

    /// A zero in a checkpoint is not a measurement, so it must be re-measured rather than kept.
    func testANonPositiveResumedCountIsRemeasured() async {
        let sweeper = PageCountSweeper(readingOrder: links(2))
        let measurer = StubMeasurer(pages: counts(2, pages: 5))

        let result = await sweeper.sweep(
            measurers: [measurer],
            previouslyMeasured: ["c1.xhtml": 0]
        )

        XCTAssertTrue(measurer.asked.contains("c1.xhtml"))
        XCTAssertEqual(result["c1.xhtml"], 5)
    }

    /// A fully resumed sweep does no work at all, which is what makes reopening a measured book
    /// instant.
    func testAFullyResumedSweepMeasuresNothing() async {
        let sweeper = PageCountSweeper(readingOrder: links(3))
        let measurer = StubMeasurer(pages: counts(3))

        let result = await sweeper.sweep(
            measurers: [measurer],
            previouslyMeasured: counts(3, pages: 6)
        )

        XCTAssertTrue(measurer.asked.isEmpty)
        XCTAssertEqual(result, counts(3, pages: 6))
    }

    // MARK: - Slicing

    /// Contiguous, not interleaved: a navigator preloads its neighbours, so a worker walking
    /// forward through adjacent resources often finds the next already loaded.
    func testSlicesAreContiguous() {
        let slices = PageCountSweeper.slices(of: Array(1 ... 10), into: 3)

        XCTAssertEqual(slices, [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10]])
    }

    func testSlicingIsExhaustiveAndOrdered() {
        for items in 1 ... 25 {
            for workers in 1 ... 5 {
                let slices = PageCountSweeper.slices(of: Array(1 ... items), into: workers)
                XCTAssertEqual(slices.flatMap { $0 }, Array(1 ... items), "\(items)/\(workers)")
                XCTAssertLessThanOrEqual(slices.count, workers, "\(items)/\(workers)")
            }
        }
    }

    func testWorkDividesBetweenTheMeasurers() async {
        let sweeper = PageCountSweeper(readingOrder: links(6))
        let a = StubMeasurer(pages: counts(6))
        let b = StubMeasurer(pages: counts(6))

        let result = await sweeper.sweep(measurers: [a, b])

        XCTAssertEqual(a.asked, ["c1.xhtml", "c2.xhtml", "c3.xhtml"])
        XCTAssertEqual(b.asked, ["c4.xhtml", "c5.xhtml", "c6.xhtml"])
        XCTAssertEqual(result.count, 6)
    }

    /// More measurers than resources must not leave an empty worker holding a slice, or ask for
    /// a resource twice.
    func testMoreMeasurersThanResourcesIsHarmless() async {
        let sweeper = PageCountSweeper(readingOrder: links(2))
        let measurers = (0 ..< 4).map { _ in StubMeasurer(pages: counts(2, pages: 2)) }

        let result = await sweeper.sweep(measurers: measurers)

        XCTAssertEqual(result, counts(2, pages: 2))
        XCTAssertEqual(measurers.flatMap(\.asked).sorted(), ["c1.xhtml", "c2.xhtml"])
    }

    func testNoMeasurersMeasuresNothing() async {
        let sweeper = PageCountSweeper(readingOrder: links(3))

        let result = await sweeper.sweep(measurers: [])

        XCTAssertTrue(result.isEmpty)
    }

    // MARK: - Progress and checkpoints

    /// The first report comes before any measuring, so a resumed sweep's bar starts where it
    /// left off instead of at zero.
    func testProgressStartsAtWhatWasAlreadyKnown() async {
        let sweeper = PageCountSweeper(readingOrder: links(4))
        var reports: [String] = []

        _ = await sweeper.sweep(
            measurers: [StubMeasurer(pages: counts(4))],
            previouslyMeasured: ["c1.xhtml": 2, "c2.xhtml": 2],
            onProgress: { done, total in reports.append("\(done)/\(total)") }
        )

        XCTAssertEqual(reports.first, "2/4")
        XCTAssertEqual(reports.last, "4/4")
    }

    func testProgressReachesTheTotal() async {
        let sweeper = PageCountSweeper(readingOrder: links(5))
        var last: (Int, Int)?

        _ = await sweeper.sweep(
            measurers: [StubMeasurer(pages: counts(5))],
            onProgress: { done, total in last = (done, total) }
        )

        XCTAssertEqual(last?.0, 5)
        XCTAssertEqual(last?.1, 5)
    }

    /// A long book checkpoints as it goes, so an interruption costs seconds rather than the
    /// whole sweep.
    func testALongSweepCheckpointsAsItGoes() async {
        let count = PageCountSweeper.checkpointInterval * 2 + 3
        let sweeper = PageCountSweeper(readingOrder: links(count))
        var checkpoints: [Int] = []

        _ = await sweeper.sweep(
            measurers: [StubMeasurer(pages: counts(count))],
            onCheckpoint: { checkpoints.append($0.count) }
        )

        // Two interval checkpoints plus the final flush.
        XCTAssertEqual(checkpoints.count, 3)
        XCTAssertEqual(checkpoints[0], PageCountSweeper.checkpointInterval)
        XCTAssertEqual(checkpoints[1], PageCountSweeper.checkpointInterval * 2)
        XCTAssertEqual(checkpoints.last, count)
    }

    /// Even a short sweep flushes once at the end, so the next open resumes rather than
    /// re-measuring work that was finished but never written down.
    func testAShortSweepStillCheckpointsOnce() async {
        let sweeper = PageCountSweeper(readingOrder: links(3))
        var checkpoints: [[String: Int]] = []

        _ = await sweeper.sweep(
            measurers: [StubMeasurer(pages: counts(3, pages: 2))],
            onCheckpoint: { checkpoints.append($0) }
        )

        XCTAssertEqual(checkpoints.count, 1, "the final flush, and only it")
        XCTAssertEqual(checkpoints.last, counts(3, pages: 2))
    }

    // MARK: - Yielding to the reader

    /// Measuring competes with the foreground navigator for render time, which the reader feels
    /// as page-turn jank. The gate is per resource so that holding off never throws away work.
    func testTheSweepWaitsOnTheIdleGateBeforeEachResource() async {
        let sweeper = PageCountSweeper(readingOrder: links(4))
        let measurer = StubMeasurer(pages: counts(4))
        var waits = 0

        _ = await sweeper.sweep(
            measurers: [measurer],
            awaitIdle: { waits += 1 }
        )

        XCTAssertEqual(waits, 4, "once per resource, not once per sweep")
    }

    /// A resumed resource is not measured, so it must not pay for the gate either.
    func testTheIdleGateIsNotWaitedOnForResumedResources() async {
        let sweeper = PageCountSweeper(readingOrder: links(4))
        var waits = 0

        _ = await sweeper.sweep(
            measurers: [StubMeasurer(pages: counts(4))],
            previouslyMeasured: ["c1.xhtml": 3, "c2.xhtml": 3],
            awaitIdle: { waits += 1 }
        )

        XCTAssertEqual(waits, 2)
    }
}
