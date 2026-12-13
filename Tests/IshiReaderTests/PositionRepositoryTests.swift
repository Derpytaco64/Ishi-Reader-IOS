import XCTest
import GRDB
@testable import IshiReader

/// The conflict rule for reading position, which is the single most consequential piece of
/// arithmetic in the app: get it wrong and the reader silently loses the user's place in a book,
/// or snaps them somewhere they did not ask to be. The Android version took three attempts to get
/// here, and each of those wrong answers is pinned down by a test below.
final class PositionRepositoryTests: XCTestCase {

    private var database: IshiDatabase!
    private var repository: PositionRepository!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        repository = PositionRepository(api: try await makeStubbedAPIClient(), database: database)
    }

    override func tearDown() {
        StubURLProtocol.reset()
        repository = nil
        database = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private let manifestURL = "http://server:15080/books/one/manifest.json"

    private func locator(_ progression: Double, href: String = "chapter1.xhtml") -> JSONValue {
        .object([
            "href": .string(href),
            "locations": .object(["totalProgression": .double(progression)]),
        ])
    }

    private func locatorJSON(_ progression: Double, href: String = "chapter1.xhtml") -> String {
        "{\"locator\":{\"href\":\"\(href)\",\"locations\":{\"totalProgression\":\(progression)}}}"
    }

    private func storedRecord() throws -> PositionRecord? {
        try database.writer.read { database in
            try PositionRecord.fetchOne(database, key: manifestURL)
        }
    }

    private func store(_ record: PositionRecord) throws {
        try database.writer.write { database in try record.upsert(database) }
    }

    private func stubPosition(_ route: Result<(status: Int, body: String), Error>) {
        StubURLProtocol.route(["/api/userdata/position": route])
    }

    // MARK: - A pending local write always wins

    /// The rule, stated as plainly as a test can state it: this device has an unsynced write, the
    /// server disagrees, and the local one is what survives -- pushed, not overwritten.
    func testAPendingLocalWritePushesAndIsNotOverwritten() async throws {
        try store(PositionRecord.saving(manifestUrl: manifestURL, locator: locator(0.2), pendingSync: true))
        stubPosition(StubURLProtocol.ok("{}"))

        let settled = await repository.reconcile(manifestURL: manifestURL)
        XCTAssertTrue(settled)

        let record = try XCTUnwrap(try storedRecord())
        XCTAssertEqual(record.locator, locator(0.2), "the local locator must survive the sync")
        XCTAssertFalse(record.pendingSync, "and must no longer be queued")

        let posted = try XCTUnwrap(StubURLProtocol.lastBody(method: "POST"))
        let body = try IshiJSON.decode(PositionRequest.self, from: posted)
        XCTAssertEqual(body.manifestUrl, manifestURL)
        XCTAssertEqual(body.locator, locator(0.2))
    }

    /// Paging deliberately backwards to re-read a chapter has to stick. Adopting whichever side
    /// was further along -- the first Android attempt -- meant the next sync re-adopted the
    /// server's older, further-on save and snapped the reader forward again.
    func testReadingBackwardsIsNotUndoneByAFurtherAlongServerPosition() async throws {
        try store(PositionRecord.saving(manifestUrl: manifestURL, locator: locator(0.1), pendingSync: true))
        // The server would answer with 90% if it were asked. It must not be asked.
        stubPosition(StubURLProtocol.ok(locatorJSON(0.9)))

        await repository.reconcile(manifestURL: manifestURL)

        let record = try XCTUnwrap(try storedRecord())
        XCTAssertEqual(progressionFromLocator(record.locator), 0.1)
        XCTAssertEqual(
            StubURLProtocol.received.compactMap(\.httpMethod),
            ["POST"],
            "a pending write is pushed without first asking the server anything"
        )
    }

    /// The second Android attempt compared save timestamps, which silently depends on the phone's
    /// clock not running behind the server's. A device whose clock is 10 minutes slow decided the
    /// server was newer on every single check, so a pending write was dropped without ever being
    /// pushed -- positions and the whole of Home appeared frozen while online.
    func testADeviceWithASlowClockStillPushesItsPendingWrite() async throws {
        let tenMinutesAgo = Millis.now() - 10 * 60 * 1000
        try store(
            PositionRecord.saving(
                manifestUrl: manifestURL,
                locator: locator(0.3),
                pendingSync: true,
                at: tenMinutesAgo
            )
        )
        stubPosition(StubURLProtocol.ok("{}"))

        await repository.reconcile(manifestURL: manifestURL)

        XCTAssertNotNil(StubURLProtocol.lastBody(method: "POST"), "the write must still be pushed")
        XCTAssertFalse(try XCTUnwrap(try storedRecord()).pendingSync)
    }

    func testAFailedPushLeavesTheRowQueued() async throws {
        try store(PositionRecord.saving(manifestUrl: manifestURL, locator: locator(0.4), pendingSync: true))
        stubPosition(StubURLProtocol.unreachable())

        let settled = await repository.reconcile(manifestURL: manifestURL)
        XCTAssertFalse(settled)

        let record = try XCTUnwrap(try storedRecord())
        XCTAssertTrue(record.pendingSync, "an unreachable server must not look like a completed sync")
        XCTAssertEqual(record.locator, locator(0.4))
    }

    /// While actively reading, a newer locator lands on every page turn, so one can easily arrive
    /// while a push is in flight. Clearing the flag off the snapshot we started with would both
    /// revert the newer position *and* mark it synced -- and since nothing retries a row that is
    /// not pending, the real latest position would never reach the server.
    func testAWriteThatLandsDuringThePushIsLeftQueued() async throws {
        try store(PositionRecord.saving(manifestUrl: manifestURL, locator: locator(0.5), pendingSync: true))

        let newer = locator(0.6)
        let simulateAPageTurn = { [database, manifestURL = self.manifestURL] in
            try? database!.writer.write { db in
                try PositionRecord.saving(manifestUrl: manifestURL, locator: newer, pendingSync: true)
                    .upsert(db)
            }
        }
        StubURLProtocol.handler = { request in
            // Stands in for the reader turning a page while the POST is on the wire.
            simulateAPageTurn()
            return .success((
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!,
                Data("{}".utf8)
            ))
        }

        let settled = await repository.reconcile(manifestURL: manifestURL)
        XCTAssertFalse(settled, "the caller has to know to try again")

        let record = try XCTUnwrap(try storedRecord())
        XCTAssertEqual(record.locator, newer, "the newer position must not be reverted")
        XCTAssertTrue(record.pendingSync, "and must still be queued, or it would never be pushed")
    }

    // MARK: - Nothing pending: adopt the server

    func testWithNothingPendingTheServersPositionIsAdopted() async throws {
        stubPosition(StubURLProtocol.ok(locatorJSON(0.75)))

        let settled = await repository.reconcile(manifestURL: manifestURL)
        XCTAssertTrue(settled)

        let record = try XCTUnwrap(try storedRecord())
        XCTAssertEqual(progressionFromLocator(record.locator), 0.75)
        XCTAssertEqual(record.progression, 0.75, "derived at write time, not left for the reader to parse")
        XCTAssertFalse(record.pendingSync, "adopting is not something to push back")
    }

    /// The bug this guards is subtle and was very visible: Home reconciles once per
    /// previously-read book on every refresh, and the server has *some* locator for any book read
    /// anywhere. Writing unconditionally re-stamped `updatedAtMillis` to "now" even when nothing
    /// had changed, so "last read" kept jumping to whatever happened to be checked most recently
    /// and Continue Reading reshuffled at random on every reload.
    func testAnUnchangedServerPositionIsNotRewritten() async throws {
        let yesterday = Millis.now() - 24 * 60 * 60 * 1000
        try store(
            PositionRecord.saving(
                manifestUrl: manifestURL,
                locator: locator(0.5),
                pendingSync: false,
                at: yesterday
            )
        )
        stubPosition(StubURLProtocol.ok(locatorJSON(0.5)))

        await repository.reconcile(manifestURL: manifestURL)

        let record = try XCTUnwrap(try storedRecord())
        XCTAssertEqual(record.updatedAtMillis, yesterday, "an identical position is not a read event")
    }

    /// The same bug one step earlier. On a *first* sighting there is no local row for the guard
    /// above to compare against, and the server's answer carries no time of its own, so an adopted
    /// position must not claim this device read the book just now -- otherwise a fresh install
    /// stamps every previously-read book "read today" and Home's ordering becomes whatever order
    /// these per-book checks happened to finish in.
    func testAFirstAdoptionDoesNotClaimThisDeviceJustReadIt() async throws {
        stubPosition(StubURLProtocol.ok(locatorJSON(0.75)))

        await repository.reconcile(manifestURL: manifestURL)

        let record = try XCTUnwrap(try storedRecord())
        XCTAssertEqual(record.updatedAtMillis, 0, "this device has no read time for it, and the server offers none")

        let timestamps = await repository.localLastReadTimestamps()
        XCTAssertEqual(timestamps[manifestURL], 0, "so Home falls back to the server's lastReadAt")
    }

    func testABookNeverReadAnywhereStaysAbsent() async throws {
        stubPosition(StubURLProtocol.ok("{}"))

        let settled = await repository.reconcile(manifestURL: manifestURL)
        XCTAssertTrue(settled, "there is nothing unresolved about a book nobody has opened")
        XCTAssertNil(try storedRecord())
    }

    func testAnUnreachableServerLeavesTheLocalRowAlone() async throws {
        try store(PositionRecord.saving(manifestUrl: manifestURL, locator: locator(0.6), pendingSync: false))
        stubPosition(StubURLProtocol.unreachable())

        let settled = await repository.reconcile(manifestURL: manifestURL)
        XCTAssertFalse(settled)
        XCTAssertEqual(try XCTUnwrap(try storedRecord()).locator, locator(0.6))
    }

    /// An unconfigured client -- the login screen has not run yet -- must not fire requests at a
    /// nil base URL, and `position` must still answer with whatever is cached.
    func testAnUnconfiguredClientReadsLocallyWithoutReachingOut() async throws {
        let repository = PositionRepository(api: APIClient(), database: database)
        try store(PositionRecord.saving(manifestUrl: manifestURL, locator: locator(0.2), pendingSync: false))

        let stored = await repository.position(manifestURL: manifestURL)
        XCTAssertEqual(progressionFromLocator(stored), 0.2)
        XCTAssertTrue(StubURLProtocol.received.isEmpty)
    }

    // MARK: - Saving

    func testSavingAPositionDerivesProgressionAndQueuesIt() async throws {
        await repository.savePosition(manifestURL: manifestURL, locator: locator(0.42))

        let record = try XCTUnwrap(try storedRecord())
        XCTAssertEqual(record.progression, 0.42)
        XCTAssertTrue(record.pendingSync)
        XCTAssertTrue(StubURLProtocol.received.isEmpty, "a save must never block on the network")
    }

    func testFlushPushesEveryQueuedRow() async throws {
        await repository.savePosition(manifestURL: "a", locator: locator(0.1))
        await repository.savePosition(manifestURL: "b", locator: locator(0.2))
        stubPosition(StubURLProtocol.ok("{}"))

        let hadPending = await repository.hasPendingPositions()
        XCTAssertTrue(hadPending)

        let settled = await repository.flushPending()
        XCTAssertTrue(settled)

        let stillPending = await repository.hasPendingPositions()
        XCTAssertFalse(stillPending)
        XCTAssertEqual(StubURLProtocol.received.filter { $0.httpMethod == "POST" }.count, 2)
    }

    // MARK: - Percent

    func testTheExactPercentCacheIsPreferredOverTheLocatorsFigure() async throws {
        try store(PositionRecord.saving(manifestUrl: manifestURL, locator: locator(0.5), pendingSync: false))

        let fromLocator = await repository.localPercent(manifestURL: manifestURL)
        XCTAssertEqual(fromLocator, 50)

        await repository.saveExactPercent(manifestURL: manifestURL, percent: 47.3)
        let exact = await repository.localPercent(manifestURL: manifestURL)
        XCTAssertEqual(exact, 47.3, "the page-accurate figure wins where there is one")

        await repository.clearExactPercent(manifestURL: manifestURL)
        let afterClear = await repository.localPercent(manifestURL: manifestURL)
        XCTAssertEqual(afterClear, 50, "and clearing it falls back rather than losing the figure")
    }

    /// Zero is reported as "not started", not as 0%, because that is what every caller means by
    /// it -- a progress border drawn at 0% is just noise on a book nobody has opened.
    func testAZeroPercentIsReportedAsNoProgress() async throws {
        try store(PositionRecord.saving(manifestUrl: manifestURL, locator: locator(0), pendingSync: false))
        let percent = await repository.localPercent(manifestURL: manifestURL)
        XCTAssertNil(percent)
    }

    func testPercentsForManyBooksComeBackKeyedByManifest() async throws {
        try store(PositionRecord.saving(manifestUrl: "a", locator: locator(0.25), pendingSync: false))
        try store(PositionRecord.saving(manifestUrl: "b", locator: locator(0.5), pendingSync: false))
        await repository.saveExactPercent(manifestURL: "b", percent: 51.5)

        let percents = await repository.localPercents(manifestURLs: ["a", "b", "never-opened"])
        XCTAssertEqual(percents, ["a": 25, "b": 51.5])
    }

    func testLocalLastReadTimestampsCoverEveryBookOpenedHere() async throws {
        try store(PositionRecord.saving(manifestUrl: "a", locator: locator(0.1), pendingSync: false, at: 1_000))
        try store(PositionRecord.saving(manifestUrl: "b", locator: locator(0.2), pendingSync: false, at: 2_000))

        let timestamps = await repository.localLastReadTimestamps()
        XCTAssertEqual(timestamps, ["a": 1_000, "b": 2_000])
    }
}
