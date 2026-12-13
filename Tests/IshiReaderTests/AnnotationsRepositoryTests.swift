import XCTest
import GRDB
@testable import IshiReader

/// The annotation store, which is where "made it offline" either works or quietly loses a
/// reader's highlight.
///
/// Every write is an upsert-by-id or a delete-by-id, so unlike a reading position there is no
/// merge arithmetic to get wrong -- what there *is* to get wrong is the overlay: a list read back
/// from a server that has not yet seen this device's writes must not appear to undo them. Android
/// hit exactly that, and the tests below pin it down from both directions.
final class AnnotationsRepositoryTests: XCTestCase {

    private var database: IshiDatabase!
    private var repository: AnnotationsRepository!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        repository = AnnotationsRepository(api: try await makeStubbedAPIClient(), database: database)
    }

    override func tearDown() {
        StubURLProtocol.reset()
        repository = nil
        database = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private let manifestURL = "http://server:15080/books/one/manifest.json"

    private func highlight(
        _ id: String,
        color: String = "yellow",
        createdAt: Double = 1_765_000_000_000
    ) -> StoredHighlight {
        StoredHighlight(
            id: id,
            locator: .object([
                "href": .string("chapter1.xhtml"),
                "text": .object(["highlight": .string("a sentence worth keeping")]),
            ]),
            color: color,
            createdAt: createdAt,
            chapterTitle: "Chapter One"
        )
    }

    private func highlightsBody(_ ids: [String], color: String = "yellow") -> String {
        let items = ids.map {
            """
            {"id":"\($0)","color":"\(color)","createdAt":1765000000000,\
            "locator":{"href":"chapter1.xhtml"},"chapterTitle":"Chapter One"}
            """
        }
        return "{\"items\":[\(items.joined(separator: ","))]}"
    }

    /// Routes by method rather than by path: a list read and a write share one path here, and
    /// several of these tests need the GET to succeed while the POST fails or the other way
    /// round. `StubURLProtocol.route` keys on path alone, so it cannot express that.
    private func route(
        get: Result<(status: Int, body: String), Error>,
        write: Result<(status: Int, body: String), Error> = StubURLProtocol.ok("{\"ok\":true}")
    ) {
        StubURLProtocol.handler = { request in
            let chosen = request.httpMethod == "GET" ? get : write
            switch chosen {
            case let .success((status, body)):
                return .success((
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: status,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!,
                    Data(body.utf8)
                ))
            case let .failure(error):
                return .failure(error)
            }
        }
    }

    private func cacheRecord(_ kind: AnnotationKind) throws -> AnnotationCacheRecord? {
        try database.writer.read { database in
            try AnnotationCacheRecord
                .filter(Column("kind") == kind && Column("manifestUrl") == manifestURL)
                .fetchOne(database)
        }
    }

    /// Non-async on purpose, like the reads below: inside an `async` test body a bare
    /// `writer.write` resolves to GRDB's async overload and wants an `await`, which is a confusing
    /// error to meet in a test that is only seeding a row.
    private func store(_ record: AnnotationCacheRecord) throws {
        try database.writer.write { database in try record.upsert(database) }
    }

    private func outboxRows() throws -> [AnnotationOutboxRecord] {
        try database.writer.read { database in
            try AnnotationOutboxRecord.order(Column("updatedAtMillis")).fetchAll(database)
        }
    }

    // MARK: - Reading

    func testAFetchedListIsReturnedAndCached() async throws {
        route(get: StubURLProtocol.ok(highlightsBody(["a", "b"])))

        let items = await repository.all(StoredHighlight.self, manifestURL: manifestURL)
        XCTAssertEqual(items.map(\.id), ["a", "b"])

        let record = try XCTUnwrap(try cacheRecord(.highlight))
        XCTAssertEqual(record.items.count, 2, "the fetched list is what the next offline read serves")
    }

    func testAnUnreachableServerFallsBackToTheCache() async throws {
        route(get: StubURLProtocol.ok(highlightsBody(["a"])))
        _ = await repository.all(StoredHighlight.self, manifestURL: manifestURL)

        route(get: StubURLProtocol.unreachable(), write: StubURLProtocol.unreachable())
        let items = await repository.all(StoredHighlight.self, manifestURL: manifestURL)

        XCTAssertEqual(items.map(\.id), ["a"], "a panel opened offline still shows the book's highlights")
    }

    /// The overlay, from the create side. The server answers with a list that does not contain
    /// the highlight made a moment ago -- because it has not received it -- and the reader must
    /// still see it.
    func testAQueuedWriteSurvivesAServerListThatDoesNotHaveItYet() async throws {
        route(get: StubURLProtocol.ok("{\"items\":[]}"), write: StubURLProtocol.unreachable())
        await repository.save(highlight("fresh"), manifestURL: manifestURL)

        let items = await repository.all(StoredHighlight.self, manifestURL: manifestURL)
        XCTAssertEqual(items.map(\.id), ["fresh"])
    }

    /// And from the delete side, which is the one that looks like a bug to a user: delete a
    /// highlight offline, and the next read must not resurrect it from the server's copy.
    func testADeleteStaysDeletedWhileTheServerStillReturnsIt() async throws {
        route(get: StubURLProtocol.ok(highlightsBody(["a", "b"])))
        _ = await repository.all(StoredHighlight.self, manifestURL: manifestURL)

        route(get: StubURLProtocol.ok(highlightsBody(["a", "b"])), write: StubURLProtocol.unreachable())
        await repository.delete(StoredHighlight.self, id: "a", manifestURL: manifestURL)

        let items = await repository.all(StoredHighlight.self, manifestURL: manifestURL)
        XCTAssertEqual(items.map(\.id), ["b"])
    }

    func testCachedReadsMakeNoRequestAtAll() async throws {
        route(get: StubURLProtocol.ok(highlightsBody(["a"])))
        _ = await repository.all(StoredHighlight.self, manifestURL: manifestURL)

        let before = StubURLProtocol.received.count
        let items = await repository.cached(StoredHighlight.self, manifestURL: manifestURL)

        XCTAssertEqual(items.map(\.id), ["a"])
        XCTAssertEqual(StubURLProtocol.received.count, before, "the book detail screen must not hit the network")
    }

    /// One entry written by a client this one does not fully understand costs only itself. The
    /// alternative -- decoding the cached array as a whole -- empties a book's entire highlight
    /// list over a single bad row.
    func testOneUnreadableCachedEntryDoesNotEmptyTheList() async throws {
        let good = try IshiJSON.value(highlight("good"))
        let bad = JSONValue.object(["id": .int(7)])
        try store(
            AnnotationCacheRecord(kind: .highlight, manifestUrl: manifestURL, items: [bad, good])
        )

        let items = await repository.cached(StoredHighlight.self, manifestURL: manifestURL)
        XCTAssertEqual(items.map(\.id), ["good"])
    }

    // MARK: - Writing

    func testASaveIsCachedAndQueuedBeforeTheNetworkIsTried() async throws {
        route(get: StubURLProtocol.unreachable(), write: StubURLProtocol.unreachable())
        await repository.save(highlight("offline"), manifestURL: manifestURL)

        XCTAssertEqual(try cacheRecord(.highlight)?.items.count, 1, "on device immediately")

        let rows = try outboxRows()
        XCTAssertEqual(rows.map(\.itemId), ["offline"])
        XCTAssertEqual(rows.first?.opType, .upsert)
        XCTAssertEqual(rows.first?.kind, .highlight)
        let pending = await repository.hasPendingWrites(manifestURL: manifestURL)
        XCTAssertTrue(pending)
    }

    func testASuccessfulPushClearsTheQueue() async throws {
        route(get: StubURLProtocol.ok("{\"items\":[]}"))
        await repository.save(highlight("pushed"), manifestURL: manifestURL)

        XCTAssertTrue(try outboxRows().isEmpty, "nothing is left to retry once the server has it")
        let pending = await repository.hasPendingWrites(manifestURL: manifestURL)
        XCTAssertFalse(pending)
    }

    /// The replacement for Android's WorkManager drain, until Phase 5 brings a real one: a write
    /// that failed is pushed again the next time the list is read, which is every time the panel
    /// opens.
    func testAFailedPushIsRetriedOnTheNextRead() async throws {
        route(get: StubURLProtocol.unreachable(), write: StubURLProtocol.unreachable())
        await repository.save(highlight("stranded"), manifestURL: manifestURL)
        XCTAssertEqual(try outboxRows().count, 1)

        route(get: StubURLProtocol.ok(highlightsBody(["stranded"])))
        let items = await repository.all(StoredHighlight.self, manifestURL: manifestURL)

        XCTAssertEqual(items.map(\.id), ["stranded"])
        XCTAssertTrue(try outboxRows().isEmpty, "the retry settled it")
    }

    func testEditingAnItemReplacesItRatherThanDuplicatingIt() async throws {
        route(get: StubURLProtocol.ok("{\"items\":[]}"), write: StubURLProtocol.unreachable())
        await repository.save(highlight("one", color: "yellow"), manifestURL: manifestURL)
        await repository.save(highlight("one", color: "blue"), manifestURL: manifestURL)

        let items = await repository.cached(StoredHighlight.self, manifestURL: manifestURL)
        XCTAssertEqual(items.count, 1, "upsert-by-id is also how a colour changes")
        XCTAssertEqual(items.first?.color, "blue")
        XCTAssertEqual(try outboxRows().count, 1, "and the queue holds one row for it, not two")
    }

    func testADeleteQueuesWithNoBody() async throws {
        route(get: StubURLProtocol.ok(highlightsBody(["a"])), write: StubURLProtocol.unreachable())
        _ = await repository.all(StoredHighlight.self, manifestURL: manifestURL)
        await repository.delete(StoredHighlight.self, id: "a", manifestURL: manifestURL)

        let row = try XCTUnwrap(try outboxRows().first)
        XCTAssertEqual(row.opType, .delete)
        XCTAssertNil(row.item, "there is nothing to send for a delete but its id")
    }

    // MARK: - Three lists, one pair of tables

    func testEachKindKeepsItsOwnRowsAndItsOwnRoute() async throws {
        route(get: StubURLProtocol.ok("{\"items\":[]}"), write: StubURLProtocol.unreachable())

        await repository.save(highlight("h"), manifestURL: manifestURL)
        await repository.save(
            StoredBookmark(id: "b", createdAt: 1_765_000_000_001),
            manifestURL: manifestURL
        )
        await repository.save(
            StoredNote(id: "n", text: "a thought", createdAt: 1_765_000_000_002),
            manifestURL: manifestURL
        )

        XCTAssertEqual(try cacheRecord(.highlight)?.items.count, 1)
        XCTAssertEqual(try cacheRecord(.bookmark)?.items.count, 1)
        XCTAssertEqual(try cacheRecord(.note)?.items.count, 1)

        let highlights = await repository.cached(StoredHighlight.self, manifestURL: manifestURL)
        XCTAssertEqual(highlights.map(\.id), ["h"], "a bookmark must not surface as a highlight")

        let paths = Set(StubURLProtocol.received.compactMap(\.url?.path))
        XCTAssertTrue(paths.contains("/api/userdata/highlights"))
        XCTAssertTrue(paths.contains("/api/userdata/bookmarks"))
        XCTAssertTrue(paths.contains("/api/userdata/notes"))
    }

    /// `createdAt` is a fractional epoch-millisecond double in real stored data. A round trip
    /// through the cache that rounded it would rewrite a timestamp this client did not create.
    func testAFractionalTimestampSurvivesTheCache() async throws {
        route(get: StubURLProtocol.unreachable(), write: StubURLProtocol.unreachable())
        let exact: Double = 1_765_000_222_000.789
        await repository.save(highlight("precise", createdAt: exact), manifestURL: manifestURL)

        let items = await repository.cached(StoredHighlight.self, manifestURL: manifestURL)
        XCTAssertEqual(items.first?.createdAt, exact)
    }

    /// The locator is opaque on purpose: the website writes keys this client never reads, and a
    /// round trip that dropped them would move the annotation.
    func testAnUnknownLocatorKeySurvivesTheRoundTrip() async throws {
        route(get: StubURLProtocol.unreachable(), write: StubURLProtocol.unreachable())
        let item = StoredBookmark(
            id: "b",
            locator: .object([
                "href": .string("chapter2.xhtml"),
                "somethingTheWebsiteWrote": .array([.int(1), .string("two")]),
            ]),
            createdAt: 1_765_000_000_000
        )
        await repository.save(item, manifestURL: manifestURL)

        let items = await repository.cached(StoredBookmark.self, manifestURL: manifestURL)
        XCTAssertEqual(items.first?.locator, item.locator)
    }
}
