import XCTest
import GRDB
@testable import IshiReader

/// The library list, and the cache that keeps it on screen.
///
/// The behaviour under test is almost entirely about failure: an unreachable server must not
/// erase someone's library, a *genuinely* empty cache must not look like an empty library, and a
/// book deleted on the server must actually disappear.
final class LibraryRepositoryTests: XCTestCase {

    private var database: IshiDatabase!
    private var repository: LibraryRepository!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        repository = LibraryRepository(api: try await makeStubbedAPIClient(), database: database)
    }

    override func tearDown() {
        StubURLProtocol.reset()
        repository = nil
        database = nil
        super.tearDown()
    }

    private func stubLibrary(_ body: String) {
        StubURLProtocol.route(["/api/books": StubURLProtocol.ok(body)])
    }

    private func realLibraryBody() throws -> String {
        String(decoding: try Fixture.data("books.json"), as: UTF8.self)
    }

    // MARK: - Fetching

    func testFetchDecodesTheRealLibraryAndCachesIt() async throws {
        stubLibrary(try realLibraryBody())

        let fetch = try await repository.fetchBooks()
        XCTAssertFalse(fetch.books.isEmpty)
        XCTAssertFalse(fetch.isStale)

        // Cached as a side effect, so a later launch can paint before the server answers.
        let cached = try await repository.cachedBooks()
        XCTAssertEqual(Set(cached.map(\.url)), Set(fetch.books.map(\.url)))
    }

    /// The point of the cache. A server that is merely unreachable must leave the shelves intact.
    func testUnreachableServerReturnsTheCachedLibraryAsStale() async throws {
        stubLibrary(try realLibraryBody())
        let fresh = try await repository.fetchBooks()

        StubURLProtocol.route(["/api/books": StubURLProtocol.unreachable()])
        let stale = try await repository.fetchBooks()

        XCTAssertEqual(Set(stale.books.map(\.url)), Set(fresh.books.map(\.url)))
        XCTAssertTrue(stale.isStale, "the caller has to know these books may not be openable")
    }

    /// A 5xx is as good a reason to fall back as a dead socket: either way the server did not
    /// give us a library, and the one on disk is better than none.
    func testServerErrorAlsoFallsBackToTheCache() async throws {
        stubLibrary(try realLibraryBody())
        _ = try await repository.fetchBooks()

        StubURLProtocol.route(["/api/books": StubURLProtocol.status(500, #"{"error":"boom"}"#)])
        let stale = try await repository.fetchBooks()
        XCTAssertFalse(stale.books.isEmpty)
        XCTAssertTrue(stale.isStale)
    }

    /// The one case where an unreachable server really is a hard failure: a first launch with no
    /// connectivity. Returning an empty list instead would render as "your library is empty",
    /// which is a lie the user cannot act on.
    func testUnreachableServerWithAnEmptyCacheFails() async throws {
        StubURLProtocol.route(["/api/books": StubURLProtocol.unreachable()])

        do {
            _ = try await repository.fetchBooks()
            XCTFail("expected noLibraryAvailable")
        } catch LibraryError.noLibraryAvailable {
            // expected
        }
    }

    /// An empty library is not the same as no library: a brand-new instance with no books
    /// genuinely returns `{"books":[]}`, and that is a success.
    func testAGenuinelyEmptyLibraryIsASuccess() async throws {
        stubLibrary(#"{"books":[]}"#)
        let fetch = try await repository.fetchBooks()
        XCTAssertTrue(fetch.books.isEmpty)
        XCTAssertFalse(fetch.isStale)
    }

    /// The cache is replaced, not merged. An upsert-only write would leave a book that has been
    /// removed from the server's folder sitting on the shelf forever, unopenable.
    func testBooksRemovedFromTheServerDisappearFromTheCache() async throws {
        stubLibrary(try realLibraryBody())
        let first = try await repository.fetchBooks()
        XCTAssertGreaterThan(first.books.count, 1)

        let survivor = try XCTUnwrap(first.books.first)
        let trimmed = BooksResponse(books: [survivor])
        stubLibrary(String(decoding: try IshiJSON.encode(trimmed), as: UTF8.self))
        _ = try await repository.fetchBooks()

        let cached = try await repository.cachedBooks()
        XCTAssertEqual(cached.map(\.url), [survivor.url])
    }

    // MARK: - Lookups

    /// Every userdata route is keyed by manifest URL, and there is no single-book endpoint, so
    /// the detail screen resolves against the cache.
    func testLookupByManifestURL() async throws {
        stubLibrary(try realLibraryBody())
        let fetch = try await repository.fetchBooks()
        let book = try XCTUnwrap(fetch.books.first)

        let found = try await repository.cachedBook(manifestURL: book.manifestURL)
        XCTAssertEqual(found?.url, book.url)

        // Looked up by the *decoded* manifest URL, not the encoded `/read/manifest/...` route.
        let lookedUpByEncodedURL = try await repository.cachedBook(manifestURL: book.url)
        XCTAssertNil(lookedUpByEncodedURL)
    }

    func testCachedBooksIsEmptyRatherThanFailingBeforeAnyFetch() async throws {
        let cachedCount = try await repository.cachedBooks().count
        XCTAssertEqual(cachedCount, 0)
    }

    // MARK: - Manifest cache

    func testClearingTheServerManifestCacheReturnsTheCount() async throws {
        StubURLProtocol.route(["/api/books": StubURLProtocol.ok(#"{"clearedCount":504}"#)])
        let clearedCount = try await repository.clearServerManifestCache()
        XCTAssertEqual(clearedCount, 504)
    }
}
