import XCTest
@testable import IshiReader

/// Custom shelves. Everything here is a mutation of one array that gets patched back whole, so
/// the risks are the ordinary ones of that shape: losing an edit, writing the wrong array, or
/// leaving the screen pointing at something that no longer exists.
@MainActor
final class ShelvesViewModelTests: XCTestCase {

    private var database: IshiDatabase!
    private var api: APIClient!
    private var prefs: LibraryPrefsRepository!
    private var model: ShelvesViewModel!
    private var server: StubPrefsServer!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        server = StubPrefsServer()
        database = try IshiDatabase.inMemory()
        api = try await makeStubbedAPIClient()
        prefs = LibraryPrefsRepository(api: api, database: database)
        model = ShelvesViewModel(
            library: LibraryRepository(api: api, database: database),
            libraryPrefs: prefs,
            api: api
        )
    }

    override func tearDown() {
        StubURLProtocol.reset()
        server = nil
        model = nil
        prefs = nil
        api = nil
        database = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func book(_ name: String) -> Book {
        Book(title: name.capitalized, author: "Author", cover: "", url: "/read/manifest/\(name)")
    }

    private var library: [Book] { [book("a"), book("b"), book("c")] }

    /// Stubs the library listing, and the prefs endpoint with a server that actually remembers
    /// what it is sent -- see `StubPrefsServer` for why a static one would make a working
    /// implementation look broken here.
    private func stub(books: [Book], shelves: [CustomShelf] = []) throws {
        let listing = try IshiJSON.encode(BooksResponse(books: books))
        if shelves.isEmpty {
            server = StubPrefsServer()
        } else {
            server = StubPrefsServer(["customShelves": try IshiJSON.value(shelves)])
        }
        server.install([
            "/api/books": StubURLProtocol.ok(String(decoding: listing, as: UTF8.self)),
        ])
    }

    private var storedShelves: [CustomShelf] {
        get async { await prefs.customShelves() }
    }

    // MARK: - Loading

    func testLoadReadsTheShelvesAndTheLibrary() async throws {
        let shelf = CustomShelf(
            id: "s1",
            name: "Queue",
            icon: "\u{1F4DA}",
            books: [ShelfBookEntry(url: "/read/manifest/a", addedAt: 1)]
        )
        try stub(books: library, shelves: [shelf])

        await model.load()

        XCTAssertEqual(model.shelves.map(\.name), ["Queue"])
        XCTAssertEqual(model.allBooks.count, 3)
    }

    /// An unreachable server with a cached library is not an error -- the shelves themselves come
    /// from library-prefs, which has its own cache.
    func testAnUnreachableServerFallsBackToTheCache() async throws {
        try stub(books: library, shelves: [CustomShelf(id: "s1", name: "Queue", icon: "\u{1F4DA}")])
        await model.load()

        StubURLProtocol.route([
            "/api/books": StubURLProtocol.unreachable(),
            "/api/userdata/library-prefs": StubURLProtocol.unreachable(),
        ])
        await model.load()

        XCTAssertEqual(model.shelves.map(\.name), ["Queue"])
        XCTAssertEqual(model.allBooks.count, 3)
        XCTAssertTrue(model.isStale)
        XCTAssertNil(model.errorMessage)
    }

    // MARK: - Resolving members

    /// A shelf keeps the order books were put on it in: it is a reading queue, not an index.
    func testAShelfsBooksComeBackInTheShelfsOwnOrder() async throws {
        let shelf = CustomShelf(
            id: "s1",
            name: "Queue",
            icon: "\u{1F4DA}",
            books: [
                ShelfBookEntry(url: "/read/manifest/c", addedAt: 1),
                ShelfBookEntry(url: "/read/manifest/a", addedAt: 2),
            ]
        )
        try stub(books: library, shelves: [shelf])
        await model.load()
        model.select("s1")

        XCTAssertEqual(
            model.selectedShelfBooks.map(\.url),
            ["/read/manifest/c", "/read/manifest/a"],
            "not alphabetical, and not by date added"
        )
    }

    /// A book deleted from the server leaves a dead entry on every shelf that held it. Dropping it
    /// silently is the website's own join-by-url behaviour -- a hole on the shelf, or an error
    /// about a book the user may not even remember, would both be worse.
    func testAnEntryWhoseBookIsGoneIsDroppedSilently() async throws {
        let shelf = CustomShelf(
            id: "s1",
            name: "Queue",
            icon: "\u{1F4DA}",
            books: [
                ShelfBookEntry(url: "/read/manifest/a", addedAt: 1),
                ShelfBookEntry(url: "/read/manifest/deleted-from-the-server", addedAt: 2),
            ]
        )
        try stub(books: library, shelves: [shelf])
        await model.load()
        model.select("s1")

        XCTAssertEqual(model.selectedShelfBooks.map(\.url), ["/read/manifest/a"])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.bookCount(of: shelf), 1, "and the count agrees with what is shown")
    }

    // MARK: - Creating and renaming

    func testCreatingAShelfPersistsIt() async throws {
        try stub(books: library)
        await model.load()

        model.openCreateForm()
        model.form?.name = "  Reading Next  "
        model.form?.icon = "\u{2B50}"
        await model.submitForm()

        XCTAssertNil(model.form, "the form closes on submit")
        XCTAssertEqual(model.shelves.map(\.name), ["Reading Next"], "trimmed")
        XCTAssertEqual(model.shelves.first?.icon, "\u{2B50}")

        let stored = await storedShelves
        XCTAssertEqual(stored.map(\.name), ["Reading Next"])
    }

    /// Creating from a book's own menu puts that book on the new shelf immediately, which is what
    /// the website's shelf form does -- otherwise the user creates a shelf and then has to go find
    /// the book again.
    func testCreatingFromABookAddsThatBookAtOnce() async throws {
        try stub(books: library)
        await model.load()

        model.openCreateForm(addingBook: book("b"))
        model.form?.name = "Favourites"
        await model.submitForm()

        XCTAssertEqual(model.shelves.first?.books.map(\.url), ["/read/manifest/b"])
    }

    func testANewShelfGetsTheDefaultIconWithoutAChoice() async throws {
        try stub(books: library)
        await model.load()

        model.openCreateForm()
        model.form?.name = "Plain"
        await model.submitForm()

        XCTAssertEqual(model.shelves.first?.icon, defaultShelfIcon)
    }

    func testABlankNameIsNotSubmittable() async throws {
        try stub(books: library)
        await model.load()

        model.openCreateForm()
        model.form?.name = "   "
        XCTAssertEqual(model.form?.canSubmit, false)

        await model.submitForm()
        XCTAssertTrue(model.shelves.isEmpty, "and submitting anyway does nothing")
    }

    /// Renaming must not disturb the shelf's members, which is the whole risk of rebuilding the
    /// value rather than mutating it.
    func testRenamingKeepsTheBooksAndTheIdentity() async throws {
        let shelf = CustomShelf(
            id: "s1",
            name: "Old",
            icon: "\u{1F4DA}",
            books: [ShelfBookEntry(url: "/read/manifest/a", addedAt: 1)]
        )
        try stub(books: library, shelves: [shelf])
        await model.load()

        model.openRenameForm("s1")
        XCTAssertEqual(model.form?.name, "Old", "the form opens pre-filled")
        XCTAssertEqual(model.form?.isEditing, true)

        model.form?.name = "New"
        model.form?.icon = "\u{2B50}"
        await model.submitForm()

        let updated = try XCTUnwrap(model.shelves.first)
        XCTAssertEqual(updated.id, "s1")
        XCTAssertEqual(updated.name, "New")
        XCTAssertEqual(updated.icon, "\u{2B50}")
        XCTAssertEqual(updated.books.map(\.url), ["/read/manifest/a"])
    }

    // MARK: - Deleting

    func testDeletingNeedsConfirmingAndThenPersists() async throws {
        try stub(
            books: library,
            shelves: [
                CustomShelf(id: "s1", name: "One", icon: "\u{1F4DA}"),
                CustomShelf(id: "s2", name: "Two", icon: "\u{2B50}"),
            ]
        )
        await model.load()

        model.requestDelete("s1")
        XCTAssertEqual(model.shelves.count, 2, "asking is not doing")

        model.cancelDelete()
        XCTAssertEqual(model.shelves.count, 2)

        model.requestDelete("s1")
        await model.confirmDelete()

        XCTAssertEqual(model.shelves.map(\.id), ["s2"])
        let stored = await storedShelves
        XCTAssertEqual(stored.map(\.id), ["s2"])
    }

    /// Deleting the shelf currently open has to send the screen back to the overview, or it would
    /// sit on a shelf that no longer exists.
    func testDeletingTheOpenShelfClosesIt() async throws {
        try stub(books: library, shelves: [CustomShelf(id: "s1", name: "One", icon: "\u{1F4DA}")])
        await model.load()
        model.select("s1")
        model.isManagingBooks = true

        model.requestDelete("s1")
        await model.confirmDelete()

        XCTAssertNil(model.selectedShelfID)
        XCTAssertFalse(model.isManagingBooks)
    }

    // MARK: - Membership

    func testTogglingAddsThenRemoves() async throws {
        try stub(books: library, shelves: [CustomShelf(id: "s1", name: "One", icon: "\u{1F4DA}")])
        await model.load()
        model.select("s1")

        await model.toggleBookInSelectedShelf(book("b"))
        XCTAssertTrue(model.isInShelf(book("b"), shelfID: "s1"))

        await model.toggleBookInSelectedShelf(book("b"))
        XCTAssertFalse(model.isInShelf(book("b"), shelfID: "s1"))

        let stored = await storedShelves
        XCTAssertEqual(stored.first?.books.count, 0, "and the removal reached the server too")
    }

    func testAddingAppendsSoTheQueueOrderIsKept() async throws {
        try stub(books: library, shelves: [CustomShelf(id: "s1", name: "One", icon: "\u{1F4DA}")])
        await model.load()
        model.select("s1")

        await model.toggle(book("c"), shelfID: "s1")
        await model.toggle(book("a"), shelfID: "s1")

        XCTAssertEqual(
            model.selectedShelfBooks.map(\.url),
            ["/read/manifest/c", "/read/manifest/a"]
        )
    }

    func testTogglingAgainstAShelfThatIsGoneDoesNothing() async throws {
        try stub(books: library)
        await model.load()
        await model.toggle(book("a"), shelfID: "no-such-shelf")
        XCTAssertTrue(model.shelves.isEmpty)
    }

    // MARK: - Reordering

    /// The array's own order is the display order -- there is no sort field -- so a move has to
    /// rewrite the array and persist it.
    func testMovingAShelfRewritesTheOrder() async throws {
        try stub(
            books: library,
            shelves: [
                CustomShelf(id: "s1", name: "One", icon: "\u{1F4DA}"),
                CustomShelf(id: "s2", name: "Two", icon: "\u{2B50}"),
                CustomShelf(id: "s3", name: "Three", icon: "\u{1F550}"),
            ]
        )
        await model.load()

        await model.moveShelf("s3", by: -1)
        XCTAssertEqual(model.shelves.map(\.id), ["s1", "s3", "s2"])

        let stored = await storedShelves
        XCTAssertEqual(stored.map(\.id), ["s1", "s3", "s2"])
    }

    func testMovingPastEitherEndIsClampedNotWrapped() async throws {
        try stub(
            books: library,
            shelves: [
                CustomShelf(id: "s1", name: "One", icon: "\u{1F4DA}"),
                CustomShelf(id: "s2", name: "Two", icon: "\u{2B50}"),
            ]
        )
        await model.load()

        await model.moveShelf("s1", by: -1)
        XCTAssertEqual(model.shelves.map(\.id), ["s1", "s2"], "the first stays first")

        await model.moveShelf("s2", by: 1)
        XCTAssertEqual(model.shelves.map(\.id), ["s1", "s2"], "and the last stays last")
    }

    // MARK: - Messages

    func testTheEmptyMessagesSayWhichEmptinessThisIs() async throws {
        try stub(books: library)
        await model.load()
        XCTAssertEqual(
            model.emptyMessage,
            "No shelves yet. Create one to group books however you like."
        )

        try stub(books: library, shelves: [CustomShelf(id: "s1", name: "Queue", icon: "\u{1F4DA}")])
        await model.load()
        model.select("s1")
        XCTAssertEqual(model.emptyMessage, "Queue is empty. Use Manage Books to add some.")

        await model.toggleBookInSelectedShelf(book("a"))
        XCTAssertNil(model.emptyMessage)
    }

    // MARK: - Offline

    /// A shelf created with no connection has to survive, because `patch` is local-first: the
    /// edit lands in the cache and the outbox, and the next successful flush pushes it.
    func testAShelfCreatedOfflineIsKeptAndQueued() async throws {
        try stub(books: library)
        await model.load()

        StubURLProtocol.route([
            "/api/books": StubURLProtocol.unreachable(),
            "/api/userdata/library-prefs": StubURLProtocol.unreachable(),
        ])

        model.openCreateForm()
        model.form?.name = "Offline Shelf"
        await model.submitForm()

        XCTAssertEqual(model.shelves.map(\.name), ["Offline Shelf"])
        let pending = await prefs.hasPendingPatch()
        XCTAssertTrue(pending, "or the shelf would be lost on the next launch")

        let stored = await storedShelves
        XCTAssertEqual(stored.map(\.name), ["Offline Shelf"], "and it reads back locally")
    }
}
