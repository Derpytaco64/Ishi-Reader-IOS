import XCTest
@testable import IshiReader

/// Home's four shelves are derived client-side from the same `/api/books` response the website
/// derives them from, so this arithmetic *is* the feature. Every rule below is one the website
/// implements in `page.tsx`; a disagreement would mean the same account's home page looks
/// different depending on which client opened it.
@MainActor
final class HomeViewModelTests: XCTestCase {

    private var database: IshiDatabase!
    private var api: APIClient!
    private var positions: PositionRepository!
    private var prefs: LibraryPrefsRepository!
    private var model: HomeViewModel!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        api = try await makeStubbedAPIClient()
        positions = PositionRepository(api: api, database: database)
        prefs = LibraryPrefsRepository(api: api, database: database)
        model = HomeViewModel(
            library: LibraryRepository(api: api, database: database),
            positions: positions,
            libraryPrefs: prefs,
            api: api
        )
    }

    override func tearDown() {
        StubURLProtocol.reset()
        model = nil
        prefs = nil
        positions = nil
        api = nil
        database = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func book(
        _ url: String,
        title: String? = nil,
        addedAt: Double? = nil,
        lastReadAt: Double? = nil,
        series: String? = nil,
        position: Double? = nil,
        isAudiobook: Bool = false
    ) -> Book {
        Book(
            title: title ?? url.uppercased(),
            author: "Author",
            cover: "",
            url: "/read/manifest/\(url)",
            isAudiobook: isAudiobook,
            addedAt: addedAt,
            lastReadAt: lastReadAt,
            series: series.map { BookSeries(name: $0, position: position) }
        )
    }

    /// Stubs the library listing plus an empty prefs blob and a position route, which is every
    /// network call a refresh makes.
    private func stub(_ books: [Book], positionProgression: Double? = nil) throws {
        let listing = try IshiJSON.encode(BooksResponse(books: books))
        var routes: [String: Result<(status: Int, body: String), Error>] = [
            "/api/books": StubURLProtocol.ok(String(decoding: listing, as: UTF8.self)),
            "/api/userdata/library-prefs": StubURLProtocol.ok(#"{"libraryPrefs":{}}"#),
        ]
        if let positionProgression {
            routes["/api/userdata/position"] = StubURLProtocol.ok(
                "{\"locator\":{\"locations\":{\"totalProgression\":\(positionProgression)}}}"
            )
        } else {
            routes["/api/userdata/position"] = StubURLProtocol.ok("{}")
        }
        StubURLProtocol.route(routes)
    }

    // MARK: - Continue Reading

    /// Newest first, capped at five. The cap is the website's, and the order is the whole point of
    /// the shelf.
    func testContinueReadingIsNewestFirstAndCappedAtFive() async throws {
        let books = (1...8).map { book("b\($0)", lastReadAt: Double($0) * 1_000) }
        try stub(books, positionProgression: 0.3)

        await model.refresh()

        XCTAssertEqual(model.continueReading.count, 5)
        XCTAssertEqual(
            model.continueReading.map(\.book.url),
            ["/read/manifest/b8", "/read/manifest/b7", "/read/manifest/b6",
             "/read/manifest/b5", "/read/manifest/b4"]
        )
    }

    func testABookNeverReadAnywhereIsNotOnTheShelf() async throws {
        try stub([book("read", lastReadAt: 1_000), book("unread")])
        await model.refresh()
        XCTAssertEqual(model.continueReading.map(\.book.url), ["/read/manifest/read"])
    }

    /// A finished book belongs on the shelf of things you have read, not the one for things you
    /// are reading.
    func testAFinishedBookDropsOffTheShelf() async throws {
        try stub([book("done", lastReadAt: 1_000)], positionProgression: 1.0)
        await model.refresh()
        XCTAssertTrue(model.continueReading.isEmpty, "100% is finished")
    }

    func testProgressIsCarriedOnEachCard() async throws {
        try stub([book("part", lastReadAt: 1_000)], positionProgression: 0.37)
        await model.refresh()
        XCTAssertEqual(model.continueReading.first?.percent, 37)
    }

    /// A book read on this device while offline has no server `lastReadAt` yet. Trusting the
    /// server's snapshot alone would leave it off the shelf until the next successful sync --
    /// exactly the book the reader is most likely to want next.
    func testABookOnlyReadLocallyStillAppears() async throws {
        let offlineBook = book("offline")
        await positions.savePosition(
            manifestURL: offlineBook.manifestURL,
            locator: .object(["locations": .object(["totalProgression": .double(0.2)])])
        )
        try stub([offlineBook])

        await model.refresh()

        XCTAssertEqual(model.continueReading.map(\.book.url), ["/read/manifest/offline"])
        XCTAssertEqual(model.continueReading.first?.percent, 20)
    }

    func testDismissingRemovesABookAndRemembersThat() async throws {
        let target = book("dismiss-me", lastReadAt: 5_000)
        try stub([target, book("other", lastReadAt: 1_000)], positionProgression: 0.3)
        await model.refresh()
        XCTAssertEqual(model.continueReading.count, 2)

        await model.dismissFromContinueReading(target)

        XCTAssertEqual(model.continueReading.map(\.book.url), ["/read/manifest/other"])
        let dismissed = await prefs.continueReadingDismissed()
        XCTAssertEqual(dismissed[target.url], 5_000, "stored at the time it was read, not now")

        // And it stays off after a reload, which is the point of storing it.
        await model.refresh()
        XCTAssertEqual(model.continueReading.map(\.book.url), ["/read/manifest/other"])
    }

    /// Dismissing is "not right now", not "never again": reading it further has to bring it back,
    /// which is why the stored value is a timestamp rather than a flag.
    func testReadingADismissedBookAgainBringsItBack() async throws {
        let target = book("again", lastReadAt: 5_000)
        await prefs.setContinueReadingDismissed([target.url: 5_000])

        try stub([target], positionProgression: 0.3)
        await model.refresh()
        XCTAssertTrue(model.continueReading.isEmpty)

        // The server now reports a later read.
        try stub([book("again", lastReadAt: 9_000)], positionProgression: 0.3)
        await model.refresh()
        XCTAssertEqual(model.continueReading.count, 1)
    }

    // MARK: - Last Series Read

    /// The shelf is the whole series, not the one volume -- picked by whichever series contains
    /// the single most recently read book anywhere in the library.
    func testLastSeriesReadIsTheWholeSeriesOrderedByPosition() async throws {
        try stub([
            book("v2", lastReadAt: 9_000, series: "Atelier", position: 2),
            book("v1", series: "Atelier", position: 1),
            book("v3", series: "Atelier", position: 3),
            book("other", lastReadAt: 1_000, series: "Elsewhere", position: 1),
        ])

        await model.refresh()

        XCTAssertEqual(
            model.lastSeriesRead.map(\.url),
            ["/read/manifest/v1", "/read/manifest/v2", "/read/manifest/v3"]
        )
        XCTAssertEqual(
            model.lastSeriesReadFocusURL,
            "/read/manifest/v2",
            "the carousel has to reveal the volume actually being read, not volume one"
        )
    }

    /// An audiobook edition is a separate shelf from the ebook one everywhere else in the app, so
    /// the two must not be merged into one carousel here.
    func testAnAudiobookSeriesIsGroupedSeparatelyFromTheEbookOne() async throws {
        try stub([
            book("ebook", lastReadAt: 9_000, series: "Dungeon", position: 1),
            book("audio", lastReadAt: 1_000, series: "Dungeon", position: 1, isAudiobook: true),
        ])

        await model.refresh()

        XCTAssertEqual(model.lastSeriesRead.map(\.url), ["/read/manifest/ebook"])
    }

    func testNoSeriesEverReadLeavesTheShelfEmpty() async throws {
        try stub([book("v1", series: "Atelier", position: 1), book("standalone", lastReadAt: 9_000)])
        await model.refresh()
        XCTAssertTrue(model.lastSeriesRead.isEmpty)
        XCTAssertNil(model.lastSeriesReadFocusURL, "nothing to focus on an empty shelf")
    }

    /// A finished series still belongs here -- unlike Continue Reading, this shelf is "where you
    /// were", so the next volume is exactly what the reader wants to see.
    func testAFinishedVolumeStillAnchorsTheSeriesShelf() async throws {
        try stub([
            book("v1", lastReadAt: 9_000, series: "Atelier", position: 1),
            book("v2", series: "Atelier", position: 2),
        ], positionProgression: 1.0)

        await model.refresh()

        XCTAssertEqual(model.lastSeriesRead.count, 2)
        XCTAssertTrue(model.continueReading.isEmpty)
    }

    // MARK: - Recently Added and My Library

    func testRecentlyAddedIsNewestFirstAndCappedAtTwenty() async throws {
        try stub((1...25).map { book("b\($0)", addedAt: Double($0)) })
        await model.refresh()

        XCTAssertEqual(model.recentlyAdded.count, 20)
        XCTAssertEqual(model.recentlyAdded.first?.url, "/read/manifest/b25")
        let dates = model.recentlyAdded.compactMap(\.addedAt)
        XCTAssertEqual(dates, dates.sorted(by: >))
    }

    /// A book with no `addedAt` sorts last rather than being dropped -- the shelf is a view of the
    /// library, and a book missing one field must still be reachable from it.
    func testABookWithNoAddedDateStillAppears() async throws {
        try stub([book("dated", addedAt: 100), book("undated")])
        await model.refresh()
        XCTAssertEqual(model.recentlyAdded.map(\.url), ["/read/manifest/dated", "/read/manifest/undated"])
    }

    func testMyLibraryIsEverythingAlphabetically() async throws {
        try stub([book("c", title: "Charlie"), book("a", title: "alpha"), book("b", title: "Bravo")])
        await model.refresh()

        XCTAssertEqual(model.myLibrary.map(\.title), ["alpha", "Bravo", "Charlie"])
        XCTAssertEqual(model.myLibrary.count, 3, "no cap on this one")
    }

    // MARK: - Loading

    func testACachedLibraryIsPaintedAndAnUnreachableServerIsNotAnError() async throws {
        try stub([book("b1", lastReadAt: 1_000, addedAt: 1)])
        await model.refresh()
        XCTAssertFalse(model.isEmpty)

        StubURLProtocol.route([
            "/api/books": StubURLProtocol.unreachable(),
            "/api/userdata/library-prefs": StubURLProtocol.unreachable(),
            "/api/userdata/position": StubURLProtocol.unreachable(),
        ])
        await model.refresh()

        XCTAssertFalse(model.isEmpty, "the shelves must not empty out")
        XCTAssertTrue(model.isStale)
        XCTAssertNil(model.errorMessage, "a cached library is not an error state")
    }

    func testNothingCachedAndNoServerIsTheOneHardFailure() async {
        StubURLProtocol.route(["/api/books": StubURLProtocol.unreachable()])
        await model.refresh()

        XCTAssertTrue(model.isEmpty)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    // MARK: - Covers

    func testCoverURLsAreMadeAbsolute() async throws {
        let listing = #"{"books":[{"title":"T","author":"A","cover":"/api/covers/x.jpg","url":"u","addedAt":1}]}"#
        StubURLProtocol.route([
            "/api/books": StubURLProtocol.ok(listing),
            "/api/userdata/library-prefs": StubURLProtocol.ok(#"{"libraryPrefs":{}}"#),
        ])
        await model.refresh()

        let book = try XCTUnwrap(model.myLibrary.first)
        XCTAssertEqual(
            model.coverURL(for: book)?.absoluteString,
            "https://ishi.example.test/api/covers/x.jpg"
        )
    }
}
