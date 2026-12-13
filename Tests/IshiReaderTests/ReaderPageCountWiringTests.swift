import XCTest
import ReadiumNavigator
import ReadiumShared
@testable import IshiReader

/// The page-count orchestration: when a sweep runs, when the cache answers instead, and what
/// happens when the layout changes under one.
///
/// Driven through a stub ``SweepStaging``, which is the whole reason that seam exists. The real
/// one needs hidden web views in a window and a settled run loop; these decisions -- which
/// fingerprint is current, whether a cached answer still applies, what a cancelled sweep is
/// allowed to write -- need none of that, and a bug in any of them would be both invisible and
/// permanent.
@MainActor
final class ReaderPageCountWiringTests: XCTestCase {

    private var api: APIClient!
    private var database: IshiDatabase!
    private var positions: PositionRepository!
    private var pageCounts: ExactPageCountRepository!
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var staging: StagingStub!
    private var model: ReaderViewModel!

    private let book = Book(
        title: "A Minimal Book",
        author: "Fixture Author",
        cover: "",
        url: "/read/manifest/aGVsbG8%3D"
    )

    /// Every resource measures the same, so the book's total is the measurer's own tally times
    /// this -- which keeps the assertions independent of how many resources the fixture has.
    private static let pagesPerResource = 5

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()

        suiteName = "ReaderPageCountWiringTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderPageCountWiringTests-\(UUID().uuidString)")

        api = try await makeStubbedAPIClient()
        database = try IshiDatabase.inMemory()
        positions = PositionRepository(api: api, database: database)
        pageCounts = ExactPageCountRepository(database: database)
        staging = StagingStub(pages: Self.pagesPerResource)

        model = ReaderViewModel(
            book: book,
            loader: PublicationLoader(
                downloads: BookDownloadRepository(api: api, directory: directory)
            ),
            positions: positions,
            readerPreferences: ReaderPreferencesStore(defaults: defaults),
            pageCounts: pageCounts,
            annotations: AnnotationsRepository(api: api, database: database),
            staging: staging
        )
    }

    override func tearDown() async throws {
        StubURLProtocol.reset()
        await model?.flushSaves()
        try? FileManager.default.removeItem(at: directory)
        model = nil
        staging = nil
        defaults?.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        pageCounts = nil
        positions = nil
        database = nil
        api = nil
        try await super.tearDown()
    }

    // MARK: - Driving

    /// A saved position in the shape the server stores, so the model has a locator to describe.
    ///
    /// Without a navigator on screen nothing else ever supplies one: `locationDidChange` is the
    /// only other source, and it needs a laid-out web view.
    private static let savedPosition = #"{"locator":{"href":"OEBPS/chapter-1.xhtml","type":"application/xhtml+xml","locations":{"position":1,"progression":0,"totalProgression":0}}}"#

    private func serveMinimalEPUB(serverPosition: String = #"{"locator":null}"#) throws {
        let data = try Fixture.data("minimal.epub")
        StubURLProtocol.handler = { request in
            let url = request.url!
            if url.path == "/api/books/download" {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/epub+zip",
                        "Content-Length": String(data.count),
                        "Content-Disposition": "attachment; filename=\"minimal.epub\"",
                    ]
                )!
                return .success((response, data))
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return .success((response, Data(serverPosition.utf8)))
        }
    }

    /// Opens the book and resolves its page count once.
    ///
    /// `resumeSweep()` is the same entry point the navigator's viewport callback uses -- it stands
    /// in for "the navigator has a frame now", which in a test it never will.
    private func openAndResolve(
        serverPosition: String = #"{"locator":null}"#
    ) async throws {
        try serveMinimalEPUB(serverPosition: serverPosition)
        await model.load()
        model.resumeSweep()
        await model.flushPageCounts()
    }

    // MARK: - Sweeping

    func testOpeningABookMeasuresItAndPublishesRealPageNumbers() async throws {
        try await openAndResolve()

        let count = try XCTUnwrap(model.pageCount)
        XCTAssertFalse(count.isLoading, "a finished sweep should stop reporting as loading")
        XCTAssertEqual(count.totalPages, Self.pagesPerResource * staging.measurer.measured.count)
        XCTAssertGreaterThanOrEqual(staging.measurer.measured.count, 2)
    }

    /// The fingerprint's whole job. Turning a page fires a viewport report, and re-measuring the
    /// book on every page turn would be the most expensive possible way to learn nothing.
    func testResolvingAgainWithTheSameLayoutDoesNotMeasureAnything() async throws {
        try await openAndResolve()
        let firstPass = staging.measurer.measured.count

        model.resumeSweep()
        await model.flushPageCounts()

        XCTAssertEqual(staging.measurer.measured.count, firstPass)
        XCTAssertEqual(staging.measurerRequests, 1)
    }

    /// A completed sweep is written to the cache, so the next open of the same book at the same
    /// layout costs a read rather than minutes of rendering.
    func testASweepIsCachedAndTheCacheIsUsedInsteadOfASecondSweep() async throws {
        try await openAndResolve()
        let total = model.pageCount?.totalPages

        // A second model over the same database and the same layout: the counts are there to be
        // found, and nothing should be measured to find them.
        let secondStaging = StagingStub(pages: Self.pagesPerResource)
        let second = ReaderViewModel(
            book: book,
            loader: PublicationLoader(
                downloads: BookDownloadRepository(api: api, directory: directory)
            ),
            positions: positions,
            readerPreferences: ReaderPreferencesStore(defaults: defaults),
            pageCounts: pageCounts,
            annotations: AnnotationsRepository(api: api, database: database),
            staging: secondStaging
        )
        await second.load()
        second.resumeSweep()
        await second.flushPageCounts()

        XCTAssertEqual(second.pageCount?.totalPages, total)
        XCTAssertTrue(secondStaging.measurer.measured.isEmpty, "the cache should have answered")
        XCTAssertEqual(secondStaging.measurerRequests, 0)
        await second.flushSaves()
    }

    /// A different layout is a different question, so the cached answer must not be reused for it.
    func testChangingTheLayoutMeasuresAgain() async throws {
        try await openAndResolve()
        let firstPass = staging.measurer.measured.count

        model.settings.fontSize = 1.8
        await model.flushPageCounts()

        XCTAssertGreaterThan(staging.measurer.measured.count, firstPass)
        XCTAssertEqual(staging.measurerRequests, 2)
    }

    /// And it measures with the *new* settings. Measuring the second pass with the ones the book
    /// was opened with would produce a plausible number for a layout nobody is looking at, and
    /// cache it as though it were right -- which nothing afterwards could tell was wrong.
    func testASecondSweepMeasuresWithTheNewSettings() async throws {
        try await openAndResolve()

        model.settings.fontSize = 1.8
        await model.flushPageCounts()

        XCTAssertEqual(staging.lastPreferences?.fontSize, 1.8)
    }

    /// A theme is not a layout. Re-measuring a 500-resource book because the reader switched to
    /// Sepia would be minutes of work for an identical answer.
    func testChangingTheThemeDoesNotMeasureAgain() async throws {
        try await openAndResolve()
        let firstPass = staging.measurer.measured.count

        model.settings.theme = .sepia
        await model.flushPageCounts()

        XCTAssertEqual(staging.measurer.measured.count, firstPass)
        XCTAssertEqual(staging.measurerRequests, 1)
    }

    // MARK: - Scrolled layout

    /// A scrolled resource is one continuous column: its viewport covers all of it, so every count
    /// is 1 and there is nothing to measure.
    func testScrolledLayoutIsNeverMeasured() async throws {
        model.settings.layout = .scrolled
        try serveMinimalEPUB()
        await model.load()

        model.resumeSweep()
        await model.flushPageCounts()

        XCTAssertTrue(staging.measurer.measured.isEmpty)
        XCTAssertNil(model.pageCount)
    }

    /// Switching to scrolled has to *drop* the counts, not just stop updating them: they describe
    /// a paginated layout the reader is no longer looking at.
    func testSwitchingToScrolledDropsThePageNumbers() async throws {
        try await openAndResolve()
        XCTAssertNotNil(model.pageCount)

        model.settings.layout = .scrolled
        await model.flushPageCounts()

        XCTAssertNil(model.pageCount)
    }

    /// And switching back measures again -- the counts it dropped are not coming back on their own.
    func testSwitchingBackFromScrolledMeasuresAgain() async throws {
        try await openAndResolve()

        model.settings.layout = .scrolled
        await model.flushPageCounts()
        model.settings.layout = .paginated
        await model.flushPageCounts()

        XCTAssertNotNil(model.pageCount)
        // Found in the cache from the first pass rather than measured a second time: the layout
        // came back to one that had already been answered.
        XCTAssertEqual(staging.measurerRequests, 1)
    }

    // MARK: - Nothing to measure against

    /// Before the navigator has a frame there is no size to fingerprint, and measuring against a
    /// zero-sized screen would cache an answer for a layout that does not exist.
    func testNothingHappensUntilTheNavigatorHasBeenLaidOut() async throws {
        staging.contentSize = nil
        try serveMinimalEPUB()
        await model.load()

        model.resumeSweep()
        await model.flushPageCounts()

        XCTAssertTrue(staging.measurer.measured.isEmpty)
        XCTAssertNil(model.pageCount)
    }

    /// A device that cannot build a single measurer gets the coarse count rather than a ring that
    /// never stops.
    func testAStagingThatBuildsNothingStopsClaimingToBeLoading() async throws {
        staging.measurerLimit = 0
        try serveMinimalEPUB()
        await model.load()

        model.resumeSweep()
        await model.flushPageCounts()

        XCTAssertNil(model.pageCount, "no count at all beats one that is permanently loading")
    }

    // MARK: - Suspending

    /// Leaving the app gives the web views back. Several of them on top of the one being read is
    /// real memory, and iOS answers pressure by killing the app.
    func testSuspendingGivesTheWebViewsBack() async throws {
        try await openAndResolve()
        let dismantlesAfterSweep = staging.dismantles

        model.suspendSweep()

        XCTAssertGreaterThan(staging.dismantles, dismantlesAfterSweep)
    }

    /// Coming back re-resolves. The completed row is there by now, so this is a cache read.
    func testResumingAfterSuspendingFindsTheCachedCounts() async throws {
        try await openAndResolve()
        let total = model.pageCount?.totalPages

        model.suspendSweep()
        model.resumeSweep()
        await model.flushPageCounts()

        XCTAssertEqual(model.pageCount?.totalPages, total)
        XCTAssertEqual(staging.measurerRequests, 1, "the cache should have answered the second time")
    }

    // MARK: - Recalculating

    /// The one way out of a page count that is wrong and cannot correct itself.
    func testRecalculatingMeasuresTheBookAgain() async throws {
        try await openAndResolve()
        let firstPass = staging.measurer.measured.count

        model.recalculatePageCounts()
        await model.flushPageCounts()

        XCTAssertGreaterThan(staging.measurer.measured.count, firstPass)
        XCTAssertEqual(staging.measurerRequests, 2)
        XCTAssertNotNil(model.pageCount)
    }

    /// It also clears the derived percentage, which is the other half of what gets stuck -- a
    /// progress figure sitting behind where the reader actually is.
    func testRecalculatingClearsTheCachedPercent() async throws {
        try await openAndResolve(serverPosition: Self.savedPosition)
        await positions.saveExactPercent(manifestURL: book.manifestURL, percent: 42)

        model.recalculatePageCounts()
        await model.flushPageCounts()

        let percent = await positions.localPercent(manifestURL: book.manifestURL)
        XCTAssertNotEqual(percent, 42, "the stale figure should not have survived")
    }

    /// Scrolled layout has no page numbers to recalculate, and the sheet disables the button --
    /// but the model must not take the request either.
    func testRecalculatingDoesNothingWhileScrolling() async throws {
        model.settings.layout = .scrolled
        try serveMinimalEPUB()
        await model.load()

        model.recalculatePageCounts()
        await model.flushPageCounts()

        XCTAssertTrue(staging.measurer.measured.isEmpty)
    }

    // MARK: - What the footer ends up saying

    /// End to end: a measured book, a locator, and a mode that asks for a page number.
    func testTheFooterShowsTheMeasuredPageNumbers() async throws {
        model.settings.positionDisplayMode = .page
        try await openAndResolve(serverPosition: Self.savedPosition)

        let total = try XCTUnwrap(model.pageCount?.totalPages)
        let footer = model.footer
        XCTAssertFalse(footer.isLoading)
        XCTAssertEqual(footer.text, "1 of \(total)", "the book opens at its first page")
    }

    /// While measuring, a page mode shows a ring rather than the coarse number it is about to
    /// replace -- a number that jumps once, by an arbitrary amount, for no visible reason.
    func testTheFooterWaitsWhileMeasuring() async throws {
        model.settings.positionDisplayMode = .pagePercent
        try serveMinimalEPUB(serverPosition: Self.savedPosition)
        await model.load()
        staging.measurer.holdsForever = true

        model.resumeSweep()
        // Deliberately not flushed: the sweep is parked inside the measurer.
        await Task.yield()

        let footer = model.footer
        XCTAssertTrue(footer.isLoading)
        XCTAssertNil(footer.text)

        model.suspendSweep()
        staging.measurer.holdsForever = false
        await model.flushPageCounts()
    }

    /// Percent-only never waits: it is derived from the locator, which needs no measuring at all.
    func testTheFooterDoesNotWaitForAPercentItAlreadyHas() async throws {
        model.settings.positionDisplayMode = .percent
        try serveMinimalEPUB(serverPosition: Self.savedPosition)
        await model.load()
        staging.measurer.holdsForever = true

        model.resumeSweep()
        await Task.yield()

        XCTAssertFalse(model.footer.isLoading)
        XCTAssertEqual(model.footer.text, "0.0%", "derived from the locator, not from a page count")

        model.suspendSweep()
        staging.measurer.holdsForever = false
        await model.flushPageCounts()
    }
}

// MARK: - Stubs

/// Hands out measurers that answer instantly, and records what was asked of it.
@MainActor
private final class StagingStub: SweepStaging {

    var contentSize: CGSize? = CGSize(width: 393, height: 852)
    /// How many measurers this device is pretending it can build. One by default, so every
    /// resource goes through the same one and the tally is a simple total.
    var measurerLimit = 1
    let measurer: MeasurerStub

    /// How many times a sweep actually asked for measurers -- which is how many times a sweep
    /// actually started, as opposed to being answered from the cache or skipped.
    private(set) var measurerRequests = 0
    private(set) var dismantles = 0

    init(pages: Int) {
        measurer = MeasurerStub(pages: pages)
    }

    /// What the last request was made with, so a test can check that a sweep after a settings
    /// change measures with the new ones rather than the ones the book was opened with.
    private(set) var lastPreferences: EPUBPreferences?

    func makeMeasurers(count: Int, preferences: EPUBPreferences) -> [any ResourceMeasuring] {
        lastPreferences = preferences
        guard measurerLimit > 0 else { return [] }
        measurerRequests += 1
        return Array(repeating: measurer, count: min(count, measurerLimit))
    }

    func dismantle() {
        dismantles += 1
    }
}

/// Answers every resource with the same page count, and can be parked to hold a sweep open.
@MainActor
private final class MeasurerStub: ResourceMeasuring {

    private let pages: Int
    private(set) var measured: [String] = []

    /// Suspends instead of answering, so a test can look at the reader mid-sweep.
    var holdsForever = false

    init(pages: Int) {
        self.pages = pages
    }

    func measure(_ link: Link) async -> Int? {
        if holdsForever {
            while !Task.isCancelled {
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(5))
            }
            return nil
        }
        measured.append(PageGeometry.key(for: link))
        return pages
    }
}
