import XCTest
@testable import IshiReader

/// Seeding a downloaded book's caches before it is opened.
///
/// The failure this exists to prevent is quiet and happens on a plane: a book downloaded
/// deliberately for the flight opens at page one with none of its highlights, because nothing
/// ever fetched them -- downloading a book fetches the file and nothing else.
final class LibraryMetadataPrefetcherTests: XCTestCase {

    private var database: IshiDatabase!
    private var api: APIClient!
    private var directory: URL!
    private var downloads: BookDownloadRepository!
    private var library: LibraryRepository!
    private var positions: PositionRepository!
    private var annotations: AnnotationsRepository!
    private var prefetcher: LibraryMetadataPrefetcher!

    /// The library's own key for a book is its `url`; the *manifest* URL -- what every userdata
    /// route and the download repository are keyed by -- is the decoded tail of it. Mixing the
    /// two up is how a downloaded book looks undownloaded to everything that asks.
    private let downloadedURL = "/read/manifest/downloaded"
    private let otherURL = "/read/manifest/not-downloaded"
    private let downloadedManifest = "downloaded"

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        api = try await makeStubbedAPIClient()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrefetcherTests-\(UUID().uuidString)")
        downloads = BookDownloadRepository(api: api, directory: directory)
        library = LibraryRepository(api: api, database: database)
        positions = PositionRepository(api: api, database: database)
        annotations = AnnotationsRepository(api: api, database: database)
        prefetcher = LibraryMetadataPrefetcher(
            library: library,
            downloads: downloads,
            positions: positions,
            annotations: annotations
        )
    }

    override func tearDown() async throws {
        StubURLProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
        prefetcher = nil
        annotations = nil
        positions = nil
        library = nil
        downloads = nil
        api = nil
        database = nil
        try await super.tearDown()
    }

    // MARK: - Stub

    /// A server with one book downloaded and one not, a position for each, and one highlight.
    private func serveEverything(books: [String]? = nil) {
        let listed = books ?? [downloadedURL, otherURL]
        let json = listed
            .map { #"{"title":"A Book","author":"","cover":"","url":"\#($0)"}"# }
            .joined(separator: ",")

        StubURLProtocol.route([
            "/api/books": StubURLProtocol.ok("{\"books\":[\(json)]}"),
            "/api/userdata/position": StubURLProtocol.ok(
                #"{"locator":{"href":"chapter3.xhtml","type":"application/xhtml+xml"}}"#
            ),
            "/api/userdata/highlights": StubURLProtocol.ok(
                #"{"items":[{"id":"h1","color":"yellow","createdAt":1765000000000}]}"#
            ),
            "/api/userdata/bookmarks": StubURLProtocol.ok(#"{"items":[]}"#),
            "/api/userdata/notes": StubURLProtocol.ok(#"{"items":[]}"#),
        ])
    }

    /// Puts a file where a downloaded book's would be, without downloading anything.
    private func pretendDownloaded(_ manifestURL: String) async throws {
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "4"]
            )!
            return .success((response, Data("book".utf8)))
        }
        _ = try await downloads.ensureDownloaded(manifestURL: manifestURL)
    }

    private func paths(_ method: String = "GET") -> [String] {
        StubURLProtocol.received
            .filter { $0.httpMethod == method }
            .compactMap { $0.url?.path }
    }

    // MARK: -

    func testADownloadedBooksPositionAndListsAreCached() async throws {
        try await pretendDownloaded(downloadedManifest)
        serveEverything()

        await prefetcher.prefetchAllDownloaded()

        let position = await positions.localPosition(manifestURL: downloadedManifest)
        XCTAssertNotNil(position, "the position was never cached, so the book opens at page one")

        let highlights = await annotations.cached(StoredHighlight.self, manifestURL: downloadedManifest)
        XCTAssertEqual(highlights.map(\.id), ["h1"])
    }

    /// The sweep is for books that are *here*. Fetching four lists for every book in a large
    /// library would be a long sweep in aid of nothing: a book with no local file cannot be
    /// opened offline anyway.
    func testABookThatIsNotDownloadedIsLeftAlone() async throws {
        try await pretendDownloaded(downloadedManifest)
        serveEverything()

        await prefetcher.prefetchAllDownloaded()

        let queries = StubURLProtocol.received.compactMap { $0.url?.query ?? "" }
        XCTAssertFalse(
            queries.contains { $0.contains("not-downloaded") },
            "a book with no local file was fetched anyway"
        )
    }

    /// Offline, the library fetch falls back to the cache and the sweep stops there -- rather
    /// than spending a timeout per list per book to learn the same thing four times over.
    func testAnUnreachableServerEndsTheSweepImmediately() async throws {
        try await pretendDownloaded(downloadedManifest)
        // Seed the cache so the fetch has something to fall back to, which is what makes it
        // *stale* rather than a hard failure.
        serveEverything()
        _ = try? await library.fetchBooks()
        StubURLProtocol.reset()
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }

        await prefetcher.prefetchAllDownloaded()

        XCTAssertEqual(paths(), ["/api/books"], "nothing should follow a stale library")
    }

    /// An audiobook's lists are the listening-side ones, which do not exist yet. Its position
    /// does, and is still worth having.
    func testAnAudiobookGetsItsPositionAndNoAnnotationLists() async {
        serveEverything()

        await prefetcher.prefetch(
            Book(title: "An Audiobook", author: "", cover: "", url: downloadedURL, isAudiobook: true)
        )

        XCTAssertEqual(paths(), ["/api/userdata/position"])
    }
}
