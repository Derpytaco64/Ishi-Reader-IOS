import XCTest
@testable import IshiReader

/// The settings drawer's own state. These values live on the server, so the thing to get right is
/// that a change shows immediately *and* reaches library-prefs -- and that one change never
/// clobbers another.
@MainActor
final class SettingsViewModelTests: XCTestCase {

    private var database: IshiDatabase!
    private var api: APIClient!
    private var prefs: LibraryPrefsRepository!
    private var model: SettingsViewModel!
    private var server: StubPrefsServer!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        server = StubPrefsServer()
        database = try IshiDatabase.inMemory()
        api = try await makeStubbedAPIClient()
        prefs = LibraryPrefsRepository(api: api, database: database)
        model = SettingsViewModel(libraryPrefs: prefs)
    }

    /// The pending patch is awaited rather than abandoned. `setTheme` and friends return before
    /// their patch is sent, so a drain still in flight when the next test installs *its* stub
    /// posts this test's settings into that one -- which is how a suite that had been passing
    /// began failing at random on the shelf-order cases, with an order no test had asked for.
    override func tearDown() async throws {
        await model?.waitForPatches()
        StubURLProtocol.reset()
        server = nil
        model = nil
        prefs = nil
        api = nil
        database = nil
        try await super.tearDown()
    }

    /// Installs a prefs endpoint that remembers what it is sent. A static stub would re-serve
    /// the original blob after a successful patch -- and since the repository clears its outbox on
    /// success, every assertion below would read back the value it started with. See
    /// `StubPrefsServer`.
    private func stubPrefs(_ blob: String = "{}") {
        let object = (try? IshiJSON.decode([String: JSONValue].self, from: Data(blob.utf8))) ?? [:]
        server = StubPrefsServer(object)
        server.install()
    }

    // MARK: - Reading

    func testReloadReadsTheStoredSettings() async {
        stubPrefs(##"{"theme":"light","accentColor":"#4C7DF0","coverSize":"large"}"##)

        await model.reload()

        XCTAssertEqual(model.settings.theme, .light)
        XCTAssertEqual(model.settings.accentColor, "#4C7DF0")
        XCTAssertEqual(model.settings.coverSize, .large)
    }

    /// An empty blob is the normal state of a fresh account, and the defaults have to be the
    /// app's own rather than whatever an uninitialised value would be.
    func testAnEmptyBlobLeavesTheDefaults() async {
        stubPrefs()
        await model.reload()
        XCTAssertEqual(model.settings, AppSettings())
    }

    /// The fetch has to be callable again after sign-in. It runs before the API client has a base
    /// URL, and a first attempt that silently got the defaults would otherwise keep them for the
    /// whole session.
    func testReloadingAfterTheClientIsConfiguredPicksUpTheRealSettings() async {
        StubURLProtocol.route(["/api/userdata/library-prefs": StubURLProtocol.unreachable()])
        await model.reload()
        XCTAssertEqual(model.settings, AppSettings())

        stubPrefs(#"{"theme":"dark","coverSize":"small"}"#)
        await model.reload()
        XCTAssertEqual(model.settings.theme, .dark)
        XCTAssertEqual(model.settings.coverSize, .small)
    }

    // MARK: - Writing

    func testSettingTheThemeAppliesAtOnceAndPatches() async {
        stubPrefs()
        await model.reload()

        model.setTheme(.light)
        XCTAssertEqual(model.settings.theme, .light, "the drawer must not wait on a round trip")

        await model.waitForPatches()
        let stored = await prefs.settings()
        XCTAssertEqual(stored.theme, .light)
    }

    func testSettingTheCoverSizePatches() async {
        stubPrefs()
        await model.reload()

        model.setCoverSize(.large)
        await model.waitForPatches()

        let stored = await prefs.settings()
        XCTAssertEqual(stored.coverSize, .large)
    }

    /// The default accent is stored as the *absence* of a choice, so clearing it has to write an
    /// explicit null rather than leaving the previous colour in place.
    func testClearingTheAccentWritesItAway() async {
        stubPrefs(##"{"accentColor":"#4C7DF0"}"##)
        await model.reload()
        XCTAssertEqual(model.settings.accentColor, "#4C7DF0")

        model.setAccentColor(nil)
        XCTAssertNil(model.settings.accentColor)

        await model.waitForPatches()
        let stored = await prefs.settings()
        XCTAssertNil(stored.accentColor, "or the old colour comes back on the next launch")
    }

    // MARK: - Shelf order and visibility

    func testHidingAShelfIsRemembered() async {
        stubPrefs()
        await model.reload()

        model.setShelfVisible(.recentlyAdded, false)
        XCTAssertFalse(model.settings.isShelfVisible(.recentlyAdded))
        XCTAssertTrue(model.settings.isShelfVisible(.myLibrary), "and only that one")

        await model.waitForPatches()
        let stored = await prefs.settings()
        XCTAssertFalse(stored.isShelfVisible(.recentlyAdded))
    }

    func testMovingAShelfReordersIt() async {
        stubPrefs()
        await model.reload()
        XCTAssertEqual(model.settings.shelfOrder, HomeShelfID.defaultOrder)

        model.moveShelf(.myLibrary, by: -1)
        XCTAssertEqual(
            model.settings.shelfOrder,
            [.continueReading, .lastSeriesRead, .myLibrary, .recentlyAdded]
        )
    }

    func testMovingPastEitherEndIsClampedNotWrapped() async {
        stubPrefs()
        await model.reload()

        model.moveShelf(.continueReading, by: -1)
        XCTAssertEqual(model.settings.shelfOrder, HomeShelfID.defaultOrder, "the first stays first")

        model.moveShelf(.myLibrary, by: 1)
        XCTAssertEqual(model.settings.shelfOrder, HomeShelfID.defaultOrder, "and the last stays last")
    }

    func testMovingBeyondOneStepIsStillBounded() async {
        stubPrefs()
        await model.reload()

        model.moveShelf(.continueReading, by: 99)
        XCTAssertEqual(model.settings.shelfOrder.last, .continueReading)
    }

    // MARK: - Concurrent edits

    /// The accent picker fires on every drag movement. Patches are serialised and each one sends
    /// the *latest* settings, so the last write always carries the final state. Left to run
    /// concurrently, an earlier request could land after the final one and leave the server
    /// holding a colour the user only passed through -- invisible until the next launch, when
    /// that is what comes back.
    func testARapidRunOfChangesLeavesTheLastOneStored() async {
        stubPrefs()
        await model.reload()

        for hex in ["#111111", "#222222", "#333333", "#444444", "#D4AF37"] {
            model.setAccentColor(hex)
        }
        XCTAssertEqual(model.settings.accentColor, "#D4AF37")

        await model.waitForPatches()
        let stored = await prefs.settings()
        XCTAssertEqual(stored.accentColor, "#D4AF37")
    }

    /// Two different settings changed in quick succession must not lose one another: each patch
    /// carries the whole settings value, so the second has to be built on the first.
    func testTwoDifferentSettingsInQuickSuccessionBothSurvive() async {
        stubPrefs()
        await model.reload()

        model.setTheme(.light)
        model.setCoverSize(.small)

        await model.waitForPatches()
        let stored = await prefs.settings()
        XCTAssertEqual(stored.theme, .light)
        XCTAssertEqual(stored.coverSize, .small)
    }
}
