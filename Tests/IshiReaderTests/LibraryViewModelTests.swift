import XCTest
@testable import IshiReader

/// What the library grid decides to show. Mostly filtering and sorting, which is exactly the kind
/// of logic that looks obviously right and is quietly wrong -- a book in two categories, or a
/// search that silently respects a tab the user forgot they were on.
@MainActor
final class LibraryViewModelTests: XCTestCase {

    private var model: LibraryViewModel!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        let api = try await makeStubbedAPIClient()
        model = LibraryViewModel(
            library: LibraryRepository(api: api, database: try IshiDatabase.inMemory()),
            api: api
        )
    }

    override func tearDown() {
        StubURLProtocol.reset()
        model = nil
        super.tearDown()
    }

    private func stubLibrary(_ body: String) {
        StubURLProtocol.route(["/api/books": StubURLProtocol.ok(body)])
    }

    // MARK: - Categorisation

    /// The three tabs partition the library: every book belongs to exactly one, and none is
    /// dropped. A comic is carved out of Books rather than appearing in both.
    func testTheTabsPartitionTheLibrary() async throws {
        stubLibrary(String(decoding: try Fixture.data("books.json"), as: UTF8.self))
        await model.load()

        var seen: [String] = []
        for tab in LibraryTab.allCases {
            model.tab = tab
            seen += model.visibleBooks.map(\.url)
        }

        XCTAssertEqual(Set(seen), Set(model.allBooks.map(\.url)), "no book may be unreachable")
        XCTAssertEqual(seen.count, Set(seen).count, "no book may appear under two tabs")
    }

    func testComicsAreNotInTheBooksTab() {
        let comic = Book(title: "C", author: "A", cover: "", url: "c", rendition: "Comic")
        let epub = Book(title: "E", author: "A", cover: "", url: "e")
        let model = LibraryViewModel.preview(books: [comic, epub])

        model.tab = .books
        XCTAssertEqual(model.visibleBooks.map(\.url), ["e"])
        model.tab = .manga
        XCTAssertEqual(model.visibleBooks.map(\.url), ["c"])
    }

    func testAudiobooksAreTheirOwnTab() {
        let model = LibraryViewModel.preview(books: LibraryViewModel.previewBooks)
        model.tab = .audiobooks
        XCTAssertTrue(model.visibleBooks.allSatisfy(\.isAudiobook))
        XCTAssertEqual(model.visibleBooks.count, 1)
    }

    // MARK: - Sorting

    /// Title A-Z, not newest-first. The website uses a different default for the library than for
    /// shelves, and matching it means the same instance looks the same on every client.
    func testTheDefaultSortIsTitleAscending() {
        let model = LibraryViewModel.preview(books: LibraryViewModel.previewBooks)
        XCTAssertEqual(model.sortMode, .titleAsc)
        let titles = model.visibleBooks.map(\.title)
        XCTAssertEqual(titles, titles.sorted { $0.localizedCompare($1) == .orderedAscending })
    }

    func testSortModeIsApplied() {
        let model = LibraryViewModel.preview(books: LibraryViewModel.previewBooks)
        model.sortMode = .addedNewest
        let dates = model.visibleBooks.compactMap(\.addedAt)
        XCTAssertEqual(dates, dates.sorted(by: >))
    }

    // MARK: - Search

    /// A search spans the whole library on purpose. Someone searching for an audiobook from the
    /// Books tab should find it, not be told it does not exist.
    func testSearchIgnoresTheCurrentTab() {
        let model = LibraryViewModel.preview(books: LibraryViewModel.previewBooks, tab: .books)
        model.searchQuery = "Sample Book 173"  // the audiobook

        XCTAssertTrue(model.isSearching)
        XCTAssertEqual(model.visibleBooks.count, 1)
        XCTAssertTrue(try! XCTUnwrap(model.visibleBooks.first).isAudiobook)
    }

    func testSearchResultsAreStillSorted() {
        let model = LibraryViewModel.preview(
            books: LibraryViewModel.previewBooks,
            sortMode: .titleDesc
        )
        model.searchQuery = "Sample"
        let titles = model.visibleBooks.map(\.title)
        XCTAssertEqual(titles, titles.sorted { $0.localizedCompare($1) == .orderedDescending })
    }

    func testClearingTheSearchRestoresTheTab() {
        let model = LibraryViewModel.preview(books: LibraryViewModel.previewBooks, tab: .manga)
        model.searchQuery = "Sample"
        XCTAssertGreaterThan(model.visibleBooks.count, 1)

        model.searchQuery = ""
        XCTAssertFalse(model.isSearching)
        XCTAssertEqual(model.visibleBooks.count, 1, "back to just the one comic")
    }

    /// A search with no results says so, and names what was searched for -- the generic "No books
    /// yet" would read as an empty library.
    func testAnEmptySearchResultSaysWhatWasSearchedFor() {
        let model = LibraryViewModel.preview(books: LibraryViewModel.previewBooks)
        model.searchQuery = "nothing matches this"
        let message = try! XCTUnwrap(model.emptyMessage)
        XCTAssertTrue(message.contains("nothing matches this"), message)
    }

    func testAnEmptyTabSaysWhichTab() {
        let model = LibraryViewModel.preview(books: [], tab: .audiobooks)
        XCTAssertEqual(model.emptyMessage, "No audiobooks yet")
    }

    // MARK: - Loading

    func testLoadPaintsTheCachedLibraryBeforeTheServerAnswers() async throws {
        // Prime the cache through a successful fetch, then make the server unreachable.
        stubLibrary(String(decoding: try Fixture.data("books.json"), as: UTF8.self))
        await model.load()
        let count = model.allBooks.count
        XCTAssertGreaterThan(count, 0)

        StubURLProtocol.route(["/api/books": StubURLProtocol.unreachable()])
        await model.load()
        XCTAssertEqual(model.allBooks.count, count, "the shelves must not empty out")
        XCTAssertTrue(model.isStale)
        XCTAssertNil(model.errorMessage, "a cached library is not an error state")
    }

    /// The one hard failure: nothing cached and no server.
    func testLoadWithNothingAvailableReportsAnError() async {
        StubURLProtocol.route(["/api/books": StubURLProtocol.unreachable()])
        await model.load()
        XCTAssertTrue(model.allBooks.isEmpty)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    /// "No books yet" and "couldn't load" are different statements, and showing the first when
    /// the second is true tells the user their library is gone.
    func testAnErrorReplacesTheEmptyMessage() {
        XCTAssertEqual(LibraryViewModel.preview(books: []).emptyMessage, "No books yet")
        XCTAssertNil(
            LibraryViewModel.preview(books: [], errorMessage: "Couldn't load your library.")
                .emptyMessage
        )
    }

    // MARK: - Covers

    func testCoverURLsAreMadeAbsolute() async throws {
        stubLibrary(#"{"books":[{"title":"T","author":"A","cover":"/api/covers/x.jpg","url":"u"}]}"#)
        await model.load()

        let book = try XCTUnwrap(model.allBooks.first)
        XCTAssertEqual(
            model.coverURL(for: book)?.absoluteString,
            "https://ishi.example.test/api/covers/x.jpg"
        )
    }

    /// The scrubbed fixtures and a server that has not generated a cover both produce an empty
    /// string here, and asking AsyncImage to load "" logs an error on every cell.
    func testAnEmptyCoverPathHasNoURL() {
        let model = LibraryViewModel.preview(books: LibraryViewModel.previewBooks)
        let book = try! XCTUnwrap(model.allBooks.first)
        XCTAssertEqual(book.cover, "")
        XCTAssertNil(model.coverURL(for: book))
    }

    // MARK: - Cover slot

    /// Audiobook covers are square. Reserving portrait height on a tab where every card is square
    /// would band each row with empty space; a mixed grid needs it so rows line up.
    func testTheUniformSlotIsOnlyDroppedOnTheAudiobooksTab() {
        let model = LibraryViewModel.preview(books: LibraryViewModel.previewBooks)
        model.tab = .books
        XCTAssertTrue(model.usesUniformCoverSlot)
        model.tab = .audiobooks
        XCTAssertFalse(model.usesUniformCoverSlot)
        model.tab = .manga
        XCTAssertTrue(model.usesUniformCoverSlot)

        // Search results are mixed, so they keep it even from the audiobooks tab.
        model.tab = .audiobooks
        model.searchQuery = "Sample"
        XCTAssertTrue(model.usesUniformCoverSlot)
    }
}
