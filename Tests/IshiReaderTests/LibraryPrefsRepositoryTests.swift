import XCTest
import GRDB
@testable import IshiReader

/// The freeform prefs blob, which is the riskiest thing in the data layer: it is shared with the
/// website, shallow-merged by the server, and holds half a dozen unrelated settings at once. A
/// mistake here does not crash, it deletes someone's custom shelves.
final class LibraryPrefsRepositoryTests: XCTestCase {

    private var database: IshiDatabase!
    private var repository: LibraryPrefsRepository!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        repository = LibraryPrefsRepository(
            api: try await makeStubbedAPIClient(),
            database: database
        )
    }

    override func tearDown() {
        StubURLProtocol.reset()
        repository = nil
        database = nil
        super.tearDown()
    }

    private func stubPrefs(_ blob: String) {
        StubURLProtocol.route([
            "/api/userdata/library-prefs": StubURLProtocol.ok("{\"libraryPrefs\":\(blob)}")
        ])
    }

    private func stubPrefsUnreachable() {
        StubURLProtocol.route(["/api/userdata/library-prefs": StubURLProtocol.unreachable()])
    }

    /// The real blob from the live server, website-written and all.
    private func realBlobBody() throws -> String {
        String(decoding: try Fixture.data("userdata_library_prefs.json"), as: UTF8.self)
    }

    // MARK: - Reading settings

    /// The divergence this port deliberately does not inherit.
    ///
    /// The real captured blob has `"coverSize": 172` -- a pixel width the *website* wrote, where
    /// both mobile clients write "small"/"medium"/"large". Android decodes the whole blob through
    /// one struct inside a `runCatching`, so that single unparseable value resets theme and accent
    /// colour too. Here it costs only itself.
    func testAWebsiteWrittenCoverSizeDoesNotTakeTheOtherSettingsDown() async throws {
        StubURLProtocol.route([
            "/api/userdata/library-prefs": StubURLProtocol.ok(try realBlobBody())
        ])

        let settings = await repository.settings()
        XCTAssertEqual(settings.coverSize, .medium, "an unparseable cover size falls back alone")
        XCTAssertEqual(settings.theme, .dark, "theme must survive it")
        XCTAssertEqual(settings.accentColor, "#c6ed35", "accent colour must survive it")
    }

    /// The website stores shelf visibility under `shelfPrefs`; both mobile clients use
    /// `shelfVisibility`. Reading the website's key as a fallback means someone who has only ever
    /// used the website does not see shelves they hid come back. The captured blob really does
    /// hide My Library this way.
    func testTheWebsitesShelfPrefsKeyIsHonouredAsAFallback() async throws {
        StubURLProtocol.route([
            "/api/userdata/library-prefs": StubURLProtocol.ok(try realBlobBody())
        ])

        let settings = await repository.settings()
        XCTAssertFalse(settings.isShelfVisible(.myLibrary))
        XCTAssertTrue(settings.isShelfVisible(.continueReading))
    }

    /// And this client's own key wins once it has written one, so the two names cannot flip-flop.
    func testThisClientsShelfVisibilityTakesPrecedence() async throws {
        stubPrefs(
            #"{"shelfPrefs":{"myLibrary":false},"shelfVisibility":{"myLibrary":true}}"#
        )
        let settings = await repository.settings()
        XCTAssertTrue(settings.isShelfVisible(.myLibrary))
    }

    func testSettingsDefaultsWhenTheBlobIsEmpty() async throws {
        stubPrefs("{}")
        let settings = await repository.settings()
        XCTAssertEqual(settings.theme, .system)
        XCTAssertNil(settings.accentColor)
        XCTAssertEqual(settings.coverSize, .medium)
        XCTAssertEqual(settings.shelfOrder, HomeShelfID.defaultOrder)
    }

    /// A stored order that predates a shelf must not make that shelf invisible -- unlisted
    /// defaults are appended rather than dropped.
    func testStoredShelfOrderKeepsUnlistedShelves() async throws {
        stubPrefs(#"{"shelfOrder":["myLibrary","recentlyAdded"]}"#)
        let settings = await repository.settings()
        XCTAssertEqual(Array(settings.shelfOrder.prefix(2)), [.myLibrary, .recentlyAdded])
        XCTAssertEqual(Set(settings.shelfOrder), Set(HomeShelfID.defaultOrder))
    }

    /// A shelf id the website added later is skipped, not treated as a parse failure.
    func testUnknownShelfIdsAreIgnored() async throws {
        stubPrefs(#"{"shelfOrder":["shelfFromTheFuture","myLibrary"]}"#)
        let settings = await repository.settings()
        XCTAssertEqual(settings.shelfOrder.first, .myLibrary)
        XCTAssertEqual(settings.shelfOrder.count, HomeShelfID.defaultOrder.count)
    }

    // MARK: - Writing settings

    /// The single most destructive mistake available here. The server shallow-merges, so a write
    /// must carry only the keys it changes; sending a whole object assembled from what this client
    /// understands would delete `customShelves` and every key the website owns.
    func testAPatchOnlyCarriesTheKeysItChanges() async throws {
        stubPrefs("{}")
        await repository.patch(["accentColor": "#EDDA49"])

        let request = try XCTUnwrap(
            StubURLProtocol.received.last { $0.httpMethod == "POST" }
        )
        let body = try XCTUnwrap(request.httpBody)
        let sent = try IshiJSON.decode([String: JSONValue].self, from: body)
        XCTAssertEqual(sent, ["accentColor": "#EDDA49"])
    }

    func testPatchSettingsSendsEveryFieldItOwns() async throws {
        stubPrefs("{}")
        var settings = AppSettings(theme: .dark, accentColor: "#EDDA49", coverSize: .large)
        settings.shelfVisibility[.myLibrary] = false
        await repository.patchSettings(settings)

        let request = try XCTUnwrap(StubURLProtocol.received.last { $0.httpMethod == "POST" })
        let sent = try IshiJSON.decode(
            [String: JSONValue].self,
            from: try XCTUnwrap(request.httpBody)
        )
        XCTAssertEqual(sent["theme"], "dark")
        XCTAssertEqual(sent["accentColor"], "#EDDA49")
        XCTAssertEqual(sent["coverSize"], "large")
        XCTAssertEqual(sent["shelfOrder"]?.arrayValue?.count, HomeShelfID.defaultOrder.count)
        XCTAssertEqual(sent["shelfVisibility"]?["myLibrary"]?.boolValue, false)
    }

    /// "No accent colour, use the app default" has to be an explicit null. Omitting the key would
    /// mean "leave whatever is there", which is the opposite instruction.
    func testClearingTheAccentColourSendsAnExplicitNull() async throws {
        stubPrefs("{\"accentColor\":\"#EDDA49\"}")
        await repository.patchSettings(AppSettings(theme: .dark, accentColor: nil))

        let request = try XCTUnwrap(StubURLProtocol.received.last { $0.httpMethod == "POST" })
        let sent = try IshiJSON.decode(
            [String: JSONValue].self,
            from: try XCTUnwrap(request.httpBody)
        )
        XCTAssertEqual(sent["accentColor"], .null)
        XCTAssertTrue(sent.keys.contains("accentColor"), "the key must be present and null")
    }

    // MARK: - Local-first writes

    /// An edit made with no server is saved on the device and left in the outbox. Reporting
    /// failure instead would be wrong: from the user's point of view the setting *did* change.
    func testAnOfflineEditIsKeptInTheOutbox() async throws {
        stubPrefsUnreachable()
        await repository.patch(["accentColor": "#EDDA49"])

        let pendingAfterOfflineEdit = await repository.hasPendingPatch()
        XCTAssertTrue(pendingAfterOfflineEdit)
        let pending = try await database.writer.read { database in
            try PendingLibraryPrefsPatchRecord.fetchOne(database, key: singletonRowID)
        }
        XCTAssertEqual(try XCTUnwrap(pending).patch["accentColor"], "#EDDA49")
    }

    func testASuccessfulPushClearsTheOutbox() async throws {
        stubPrefs("{}")
        await repository.patch(["accentColor": "#EDDA49"])
        let pendingAfterSuccessfulPush = await repository.hasPendingPatch()
        XCTAssertFalse(pendingAfterSuccessfulPush)
    }

    /// Successive offline edits merge into one row rather than queueing separately, and the push
    /// carries the whole accumulated patch -- otherwise an older edit stays stranded behind a
    /// newer one forever.
    func testSuccessiveOfflineEditsAccumulateAndFlushTogether() async throws {
        stubPrefsUnreachable()
        await repository.patch(["accentColor": "#EDDA49"])
        await repository.patch(["theme": "dark"])

        stubPrefs("{}")
        let flushed = await repository.flushPendingPatch()
        XCTAssertTrue(flushed)

        let request = try XCTUnwrap(StubURLProtocol.received.last { $0.httpMethod == "POST" })
        let sent = try IshiJSON.decode(
            [String: JSONValue].self,
            from: try XCTUnwrap(request.httpBody)
        )
        XCTAssertEqual(sent["accentColor"], "#EDDA49")
        XCTAssertEqual(sent["theme"], "dark")
        let pendingAfterFlush = await repository.hasPendingPatch()
        XCTAssertFalse(pendingAfterFlush)
    }

    func testFlushingAnEmptyOutboxSucceedsWithoutSending() async throws {
        stubPrefs("{}")
        let emptyFlush = await repository.flushPendingPatch()
        XCTAssertTrue(emptyFlush)
        XCTAssertFalse(StubURLProtocol.received.contains { $0.httpMethod == "POST" })
    }

    func testFlushReportsFailureSoItCanBeRetried() async throws {
        stubPrefsUnreachable()
        await repository.patch(["theme": "dark"])
        let failedFlush = await repository.flushPendingPatch()
        XCTAssertFalse(failedFlush)
        let pendingAfterFailedFlush = await repository.hasPendingPatch()
        XCTAssertTrue(pendingAfterFailedFlush)
    }

    /// A read right after an offline edit can reach the server before the outbox flushes.
    /// Without the pending overlay the user would watch the accent colour they just picked flick
    /// back to the old one.
    func testPendingEditsOverlayWhateverTheServerReturns() async throws {
        stubPrefsUnreachable()
        await repository.patch(["accentColor": "#EDDA49"])

        // Server now reachable, but still serving the pre-edit value.
        stubPrefs("{\"accentColor\":\"#000000\",\"theme\":\"light\"}")
        let settings = await repository.settings()
        XCTAssertEqual(settings.accentColor, "#EDDA49", "the local edit must win")
        XCTAssertEqual(settings.theme, .light, "untouched keys still come from the server")
    }

    /// An unreachable server falls back to the last blob this device saw, so the whole settings
    /// drawer does not reset to defaults on a train.
    func testUnreachableServerUsesTheCachedBlob() async throws {
        stubPrefs("{\"theme\":\"dark\",\"accentColor\":\"#c6ed35\"}")
        _ = await repository.settings()

        stubPrefsUnreachable()
        let settings = await repository.settings()
        XCTAssertEqual(settings.theme, .dark)
        XCTAssertEqual(settings.accentColor, "#c6ed35")
    }

    // MARK: - Shelves and other keys

    func testCustomShelvesRoundTrip() async throws {
        stubPrefs("{}")
        let shelves = [
            CustomShelf(
                id: "s1",
                name: "Reading Next",
                icon: "\u{1F4D6}",
                books: [ShelfBookEntry(url: "/read/manifest/a", addedAt: 1765000000000.5)]
            )
        ]
        await repository.setCustomShelves(shelves)

        let request = try XCTUnwrap(StubURLProtocol.received.last { $0.httpMethod == "POST" })
        let sent = try IshiJSON.decode(
            [String: JSONValue].self,
            from: try XCTUnwrap(request.httpBody)
        )
        XCTAssertEqual(sent.keys.sorted(), ["customShelves"])

        let shelvesValue = try XCTUnwrap(sent["customShelves"])
        stubPrefs(
            String(
                decoding: try IshiJSON.encode(["customShelves": shelvesValue]),
                as: UTF8.self
            )
        )
        let storedShelves = await repository.customShelves()
        XCTAssertEqual(storedShelves, shelves)
    }

    /// One malformed shelf must not empty the list wholesale, and must not disturb other keys.
    func testAMalformedShelvesValueDegradesToEmptyWithoutAffectingSettings() async throws {
        stubPrefs(#"{"customShelves":"not an array","theme":"dark"}"#)
        let shelvesFromAMalformedValue = await repository.customShelves()
        XCTAssertEqual(shelvesFromAMalformedValue, [])
        let themeAlongsideMalformedShelves = await repository.settings().theme
        XCTAssertEqual(themeAlongsideMalformedShelves, .dark)
    }

    func testContinueReadingDismissals() async throws {
        stubPrefs(#"{"continueReadingDismissed":{"https://m.test/a.json":1765000000000.5}}"#)
        let dismissed = await repository.continueReadingDismissed()
        XCTAssertEqual(
            try XCTUnwrap(dismissed["https://m.test/a.json"]),
            1765000000000.5,
            accuracy: 0.001
        )
    }

    func testAniListLinkCanBeAddedAndRemoved() async throws {
        stubPrefs(#"{"anilistLinks":{"sample series":{"mediaId":12,"syncEnabled":true}}}"#)
        let linkedMediaID = await repository.aniListLinks()["sample series"]?.mediaId
        XCTAssertEqual(linkedMediaID, 12)

        await repository.setAniListLink(seriesKey: "sample series", link: nil)
        let request = try XCTUnwrap(StubURLProtocol.received.last { $0.httpMethod == "POST" })
        let sent = try IshiJSON.decode(
            [String: JSONValue].self,
            from: try XCTUnwrap(request.httpBody)
        )
        XCTAssertEqual(sent["anilistLinks"], .object([:]), "unlinking rewrites the whole map")
    }
}
