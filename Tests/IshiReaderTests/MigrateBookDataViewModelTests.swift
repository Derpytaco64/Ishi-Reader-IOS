import XCTest
@testable import IshiReader

/// The migration flow, which is the one screen in this app that destroys data on purpose.
///
/// What is worth pinning down is not the happy path -- it is that the destination can never be
/// the source, that a failed migration leaves the flow where it was rather than claiming success,
/// and that reopening the sheet does not resume someone else's half-finished choice.
@MainActor
final class MigrateBookDataViewModelTests: XCTestCase {

    private var database: IshiDatabase!
    private var api: APIClient!
    private var model: MigrateBookDataViewModel!

    private let oldBook = Book(title: "Dubliners", author: "James Joyce", cover: "", url: "/read/manifest/old")
    private let newBook = Book(title: "Dubliners", author: "James Joyce", cover: "", url: "/read/manifest/new")
    private let unrelated = Book(title: "Another Book", author: "Someone Else", cover: "", url: "/read/manifest/other")

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        api = try await makeStubbedAPIClient()
        model = MigrateBookDataViewModel(
            library: LibraryRepository(api: api, database: database),
            positions: PositionRepository(api: api, database: database),
            annotations: AnnotationsRepository(api: api, database: database),
            migration: BookMigrationRepository(api: api)
        )
    }

    override func tearDown() {
        StubURLProtocol.reset()
        model = nil
        api = nil
        database = nil
        super.tearDown()
    }

    // MARK: - Stub

    private func serve(migrate: Result<(status: Int, body: String), Error> = StubURLProtocol.ok("{}")) {
        let books = [oldBook, newBook, unrelated]
            .map { #"{"title":"\#($0.title)","author":"\#($0.author)","cover":"","url":"\#($0.url)"}"# }
            .joined(separator: ",")

        StubURLProtocol.route([
            "/api/books": StubURLProtocol.ok("{\"books\":[\(books)]}"),
            "/api/userdata/position": StubURLProtocol.ok(
                #"{"locator":{"href":"c.xhtml","type":"application/xhtml+xml","locations":{"totalProgression":0.42}}}"#
            ),
            "/api/userdata/highlights": StubURLProtocol.ok(
                #"{"highlights":[{"id":"h1","color":"yellow","createdAt":1},{"id":"h2","color":"blue","createdAt":2}]}"#
            ),
            "/api/userdata/bookmarks": StubURLProtocol.ok(#"{"bookmarks":[]}"#),
            "/api/userdata/notes": StubURLProtocol.ok(#"{"notes":[{"id":"n1","text":"a thought","createdAt":1}]}"#),
            "/api/userdata/migrateBookData": migrate,
        ])
    }

    // MARK: - The list

    func testTheDestinationListCannotOfferTheSourceBack() async {
        serve()
        await model.start()
        await model.pickSource(oldBook)

        let candidates = model.candidates(excluding: model.source)

        XCTAssertFalse(
            candidates.contains { $0.url == self.oldBook.url },
            "migrating a book onto itself is the one choice that is never meaningful"
        )
        XCTAssertEqual(candidates.count, 2)
    }

    /// Two entries for one book is the exact situation this screen exists for, so the search has
    /// to match on author as well as title -- the titles are identical by definition.
    func testTheSearchMatchesTitleOrAuthor() async {
        serve()
        await model.start()

        model.query = "joyce"
        XCTAssertEqual(model.candidates(excluding: nil).count, 2)

        model.query = "another"
        XCTAssertEqual(model.candidates(excluding: nil).map(\.url), [unrelated.url])

        model.query = "nothing matches this"
        XCTAssertTrue(model.candidates(excluding: nil).isEmpty)
    }

    // MARK: - What a pick shows

    func testAPickedBookShowsWhatItHasToLose() async {
        serve()
        await model.start()

        await model.pickSource(oldBook)

        let summary = model.sourceSummary
        XCTAssertEqual(summary?.percent, 42)
        XCTAssertEqual(summary?.highlights, 2)
        XCTAssertEqual(summary?.notes, 1)
        XCTAssertEqual(summary?.bookmarks, 0)
        XCTAssertFalse(model.isLoadingSourceSummary)
    }

    func testTheChipsReadAsSentencesRatherThanBareNumbers() {
        let summary = BookDataSummary(percent: 42, isAudiobook: false, highlights: 2, bookmarks: 0, notes: 1)
        XCTAssertEqual(
            summary.chips,
            ["Progress: 42.0%", "Highlights: 2", "Bookmarks: 0", "Notes: 1"]
        )
    }

    func testABookNobodyHasOpenedSaysSoRatherThanShowingZero() {
        let summary = BookDataSummary(percent: nil, isAudiobook: false)
        XCTAssertEqual(summary.chips.first, "Progress: Not started")
    }

    /// An audiobook has no annotation lists on this client yet, and claiming it has none of each
    /// would be a claim about data this build cannot see.
    func testAnAudiobookShowsOnlyItsProgress() {
        let summary = BookDataSummary(percent: 10, isAudiobook: true)
        XCTAssertEqual(summary.chips, ["Progress: 10.0%"])
    }

    // MARK: - Doing it

    func testAFinishedMigrationSentTheTwoBooksItWasShown() async {
        serve()
        await model.start()
        await model.pickSource(oldBook)
        model.continueFromSource()
        await model.pickDestination(newBook)
        model.continueFromDestination()

        await model.confirm()

        XCTAssertEqual(model.step, .done)
        XCTAssertNil(model.errorMessage)
        let body = StubURLProtocol.lastBody().flatMap { String(data: $0, encoding: .utf8) } ?? ""
        XCTAssertTrue(body.contains(oldBook.manifestURL), body)
        XCTAssertTrue(body.contains(newBook.manifestURL), body)
    }

    /// A failure leaves the flow on the confirmation with both picks intact: the two books are
    /// still the right two, and the only thing that went wrong was the network.
    func testAFailedMigrationStaysOnTheConfirmationWithSomethingToSay() async {
        serve(migrate: StubURLProtocol.status(500, #"{"error":"Couldn't migrate book data"}"#))
        await model.start()
        await model.pickSource(oldBook)
        model.continueFromSource()
        await model.pickDestination(newBook)
        model.continueFromDestination()

        await model.confirm()

        XCTAssertEqual(model.step, .confirm)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isSubmitting)
        XCTAssertEqual(model.source?.url, oldBook.url)
        XCTAssertEqual(model.destination?.url, newBook.url)
    }

    func testGoingBackFromTheConfirmationClearsTheError() async {
        serve(migrate: StubURLProtocol.status(500))
        await model.start()
        await model.pickSource(oldBook)
        model.continueFromSource()
        await model.pickDestination(newBook)
        model.continueFromDestination()
        await model.confirm()

        model.backToDestination()

        XCTAssertEqual(model.step, .destination)
        XCTAssertNil(model.errorMessage)
    }

    /// Reopening the sheet starts over. Resuming someone's half-finished choice is how the wrong
    /// book gets overwritten.
    func testReopeningStartsFromNothing() async {
        serve()
        await model.start()
        await model.pickSource(oldBook)
        model.continueFromSource()
        await model.pickDestination(newBook)

        await model.start()

        XCTAssertEqual(model.step, .source)
        XCTAssertNil(model.source)
        XCTAssertNil(model.destination)
        XCTAssertNil(model.sourceSummary)
        XCTAssertEqual(model.query, "")
    }

    /// Neither step advances on nothing: a Continue that fires with no pick would take the flow
    /// to a confirmation about a book nobody chose.
    func testAStepWithNothingPickedDoesNotAdvance() async {
        serve()
        await model.start()

        model.continueFromSource()
        XCTAssertEqual(model.step, .source)

        await model.pickSource(oldBook)
        model.continueFromSource()
        model.continueFromDestination()
        XCTAssertEqual(model.step, .destination)
    }
}
