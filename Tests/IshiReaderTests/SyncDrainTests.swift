import XCTest
@testable import IshiReader

/// The coordinator over the three queues that actually exist, rather than over fakes.
///
/// `SyncCoordinatorTests` proves the scheduling; this proves the wiring -- that each repository's
/// conformance reaches its own outbox, and that a write made with the server unreachable is still
/// there, and still pushable, when it comes back. That is the whole promise of the offline story,
/// and it is the one thing a mistake in `OutboxDrain.swift` would silently break: a drain wired to
/// the wrong queue still returns true.
final class SyncDrainTests: XCTestCase {

    private var database: IshiDatabase!
    private var api: APIClient!
    private var positions: PositionRepository!
    private var prefs: LibraryPrefsRepository!
    private var annotations: AnnotationsRepository!
    private var coordinator: SyncCoordinator!

    private let manifestURL = "http://server:15080/books/one/manifest.json"

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        api = try await makeStubbedAPIClient()
        positions = PositionRepository(api: api, database: database)
        prefs = LibraryPrefsRepository(api: api, database: database)
        annotations = AnnotationsRepository(api: api, database: database)
        coordinator = SyncCoordinator(api: api, drains: [positions, annotations, prefs])
    }

    override func tearDown() {
        StubURLProtocol.reset()
        coordinator = nil
        annotations = nil
        prefs = nil
        positions = nil
        api = nil
        database = nil
        super.tearDown()
    }

    // MARK: - Helpers

    /// Every request fails to connect, which is what being offline looks like from here.
    private func goOffline() {
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }
    }

    /// Everything succeeds, with an empty-ish body each route can decode.
    private func goOnline() {
        StubURLProtocol.route([
            "/api/userdata/position": StubURLProtocol.ok(#"{"locator":null}"#),
            "/api/userdata/library-prefs": StubURLProtocol.ok(#"{"prefs":{}}"#),
            "/api/userdata/highlights": StubURLProtocol.ok(#"{"highlights":[]}"#),
            "/api/userdata/notes": StubURLProtocol.ok(#"{"notes":[]}"#),
            "/api/userdata/bookmarks": StubURLProtocol.ok(#"{"bookmarks":[]}"#),
        ])
    }

    private func highlight(_ id: String) -> StoredHighlight {
        StoredHighlight(
            id: id,
            locator: .object(["href": .string("chapter1.xhtml"), "type": .string("application/xhtml+xml")]),
            color: "yellow",
            createdAt: 1_765_000_000_000
        )
    }

    private func writeOneOfEachOffline() async {
        goOffline()
        await positions.savePosition(manifestURL: manifestURL, locator: .object(["href": .string("chapter2.xhtml")]))
        await annotations.save(highlight("h1"), manifestURL: manifestURL)
        await prefs.patch(["accentColor": .string("#4C7DF0")])
    }

    // MARK: -

    func testAWriteMadeOfflineIsStillQueuedAfterwards() async {
        await writeOneOfEachOffline()

        let pending = await coordinator.hasPendingWork()
        XCTAssertTrue(pending)

        let settled = await coordinator.sync()
        XCTAssertFalse(settled, "the server is still unreachable, so nothing can have settled")
    }

    func testEverythingQueuedOfflineGoesOutOnTheNextSync() async {
        await writeOneOfEachOffline()
        goOnline()

        let settled = await coordinator.sync()

        XCTAssertTrue(settled)
        let stillPending = await coordinator.hasPendingWork()
        XCTAssertFalse(stillPending)
    }

    /// Each queue reached its own route, rather than one of them reporting success for work it
    /// never sent -- which is exactly what a conformance wired to the wrong repository looks like.
    func testEachQueueReachesItsOwnRoute() async {
        await writeOneOfEachOffline()
        goOnline()
        StubURLProtocol.received = []

        await coordinator.sync()

        let posted = StubURLProtocol.received
            .filter { $0.httpMethod == "POST" }
            .compactMap { $0.url?.path }
        XCTAssertTrue(posted.contains("/api/userdata/position"), "\(posted)")
        XCTAssertTrue(posted.contains("/api/userdata/highlights"), "\(posted)")
        XCTAssertTrue(posted.contains("/api/userdata/library-prefs"), "\(posted)")
    }

    /// A second sync with nothing left sends nothing at all. The outbox being cleared is what
    /// stops a reading position from being re-pushed on every foreground entry forever.
    func testASecondSyncSendsNothing() async {
        await writeOneOfEachOffline()
        goOnline()
        await coordinator.sync()
        StubURLProtocol.received = []

        let settled = await coordinator.sync()

        XCTAssertTrue(settled)
        XCTAssertEqual(StubURLProtocol.received.count, 0, "nothing was queued, so nothing should have been sent")
    }

    /// The annotation drain walks rows of every kind, not just the one the panel happened to open
    /// -- the per-book retry it shares a push with only ever reaches one book at a time.
    func testTheAnnotationDrainCoversEveryKindAndEveryBook() async {
        let otherBook = "http://server:15080/books/two/manifest.json"
        goOffline()
        await annotations.save(highlight("h1"), manifestURL: manifestURL)
        await annotations.save(
            StoredNote(id: "n1", locator: nil, text: "a thought", createdAt: 1_765_000_000_000),
            manifestURL: otherBook
        )
        await annotations.save(
            StoredBookmark(id: "b1", createdAt: 1_765_000_000_000),
            manifestURL: otherBook
        )
        goOnline()
        StubURLProtocol.received = []

        let settled = await annotations.flushOutbox()

        XCTAssertTrue(settled)
        let posted = Set(
            StubURLProtocol.received
                .filter { $0.httpMethod == "POST" }
                .compactMap { $0.url?.path }
        )
        XCTAssertEqual(
            posted,
            ["/api/userdata/highlights", "/api/userdata/notes", "/api/userdata/bookmarks"]
        )
    }
}
