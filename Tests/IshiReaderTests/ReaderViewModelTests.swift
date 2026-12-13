import XCTest
import ReadiumNavigator
import ReadiumShared
@testable import IshiReader

/// Opening a book, from the tap on Read to a navigator that exists.
///
/// Constructing an `EPUBNavigatorViewController` is the part worth testing headlessly: it throws,
/// it is the only thing between a parsed publication and a page on screen, and with no Mac in the
/// loop a failure there would otherwise first show up as a blank reader on a phone.
@MainActor
final class ReaderViewModelTests: XCTestCase {

    private var api: APIClient!
    private var database: IshiDatabase!
    private var positions: PositionRepository!
    private var directory: URL!
    private var model: ReaderViewModel!

    private let book = Book(
        title: "A Minimal Book",
        author: "Fixture Author",
        cover: "",
        url: "/read/manifest/aGVsbG8%3D"
    )

    /// A suite of its own per test, so a settings write cannot leak into the next one or into the
    /// simulator's real defaults.
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()

        suiteName = "ReaderViewModelTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)

        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderViewModelTests-\(UUID().uuidString)")
        api = try await makeStubbedAPIClient()
        database = try IshiDatabase.inMemory()
        positions = PositionRepository(api: api, database: database)
        model = ReaderViewModel(
            book: book,
            loader: PublicationLoader(
                downloads: BookDownloadRepository(api: api, directory: directory)
            ),
            positions: positions,
            readerPreferences: ReaderPreferencesStore(defaults: defaults),
            pageCounts: ExactPageCountRepository(database: database),
            annotations: AnnotationsRepository(api: api, database: database)
        )
    }

    override func tearDown() async throws {
        StubURLProtocol.reset()
        try? FileManager.default.removeItem(at: directory)
        await model?.flushSaves()
        model = nil
        defaults?.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        positions = nil
        database = nil
        api = nil
        try await super.tearDown()
    }

    /// Routes by path: the download gets the file, `/api/userdata/position` gets whatever the
    /// server is pretending to hold. Opening a book hits both, and answering one request with the
    /// other's body would make every test quietly exercise a decode failure.
    private func serve(
        _ name: String,
        contentType: String,
        serverPosition: String = #"{"locator":null}"#
    ) throws {
        let data = try Fixture.data(name)
        StubURLProtocol.handler = { request in
            let url = request.url!
            if url.path == "/api/books/download" {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": contentType,
                        "Content-Length": String(data.count),
                        "Content-Disposition": "attachment; filename=\"\(name)\"",
                    ]
                )!
                return .success((response, data))
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return .success((response, Data(serverPosition.utf8)))
        }
    }

    private func serveMinimalEPUB(serverPosition: String = #"{"locator":null}"#) throws {
        try serve("minimal.epub", contentType: "application/epub+zip",
                  serverPosition: serverPosition)
    }

    /// A locator pointing at the second chapter of `minimal.epub`, in the shape the server stores.
    ///
    /// `totalProgression` is optional because it decides *which* resolution path runs: Readium's
    /// own `locate` falls back to it when an href is unknown, so leaving it out is the only way
    /// to exercise the position-number fallback this app adds on top.
    private static func locatorJSON(
        href: String = "OEBPS/chapter-2.xhtml",
        position: Int = 2,
        totalProgression: Double? = 0.5
    ) -> String {
        var locations = #""position":\#(position),"progression":0"#
        if let totalProgression {
            locations += #","totalProgression":\#(totalProgression)"#
        }
        return #"{"href":"\#(href)","type":"application/xhtml+xml","locations":{\#(locations)}}"#
    }

    // MARK: - Opening

    func testOpeningABookProducesANavigator() async throws {
        try serveMinimalEPUB()

        await model.load()

        XCTAssertNotNil(model.navigator)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    /// The screen's `.task` can run again on a reappearance, and rebuilding the navigator there
    /// would throw away the reader's place in the book.
    func testLoadingAgainKeepsTheNavigatorItAlreadyHas() async throws {
        try serveMinimalEPUB()
        await model.load()
        let first = try XCTUnwrap(model.navigator)
        let requests = StubURLProtocol.received.count

        await model.load()

        XCTAssertTrue(model.navigator === first)
        XCTAssertEqual(StubURLProtocol.received.count, requests)
    }

    // MARK: - Failing

    func testAnUnreachableServerLeavesAMessageAndNoNavigator() async {
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }

        await model.load()

        XCTAssertNil(model.navigator)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.errorMessage, "Couldn't reach the server.")
    }

    /// The message has to be the download's own, not a generic one: "couldn't reach the server"
    /// and "this book is in a format this app can't open" lead to completely different actions.
    func testAFileThatIsNotAPublicationSaysSo() async throws {
        try serve("books.json", contentType: "application/json")

        await model.load()

        XCTAssertNil(model.navigator)
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertFalse(message.isEmpty)
        XCTAssertNotEqual(message, "Couldn't reach the server.")
    }

    /// Retry has to clear the failure as well as try again -- a retry that succeeded while
    /// leaving the error message on screen would show the failure over the open book.
    func testRetryingAfterAFailureOpensTheBook() async throws {
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }
        await model.load()
        XCTAssertNotNil(model.errorMessage)

        try serveMinimalEPUB()
        await model.retry()

        XCTAssertNotNil(model.navigator)
        XCTAssertNil(model.errorMessage)
    }

    // MARK: - Position

    /// The whole point of 3d: a book reopens where it was left, including when that position was
    /// set on the website or another device, since `position(manifestURL:)` reconciles first.
    func testASavedPositionIsWhereTheBookOpens() async throws {
        try serveMinimalEPUB(serverPosition: #"{"locator":\#(Self.locatorJSON())}"#)

        await model.load()

        let navigator = try XCTUnwrap(model.navigator)
        XCTAssertTrue(
            navigator.currentLocation?.href.string.hasSuffix("chapter-2.xhtml") ?? false,
            "opened at \(String(describing: navigator.currentLocation?.href))"
        )
    }

    /// An href this copy of the book does not have must not reach the navigator. Two parsers of
    /// the same file can name the same resource differently -- the website's reader says so in as
    /// many words -- and the position number is what they agree on.
    func testAPositionWhoseHrefIsUnknownIsResolvedByItsPositionNumber() async throws {
        // No `totalProgression`, so Readium's own fallback cannot fire and the position number
        // is the only thing left to resolve against.
        let foreign = Self.locatorJSON(
            href: "EPUB/text/part0002.xhtml",
            position: 2,
            totalProgression: nil
        )
        try serveMinimalEPUB(serverPosition: #"{"locator":\#(foreign)}"#)

        await model.load()

        let navigator = try XCTUnwrap(model.navigator)
        let href = try XCTUnwrap(navigator.currentLocation?.href.string)
        XCTAssertFalse(href.contains("part0002"), "a foreign href reached the navigator")
        XCTAssertTrue(href.hasSuffix("chapter-2.xhtml"), href)
    }

    /// Neither resolvable nor fatal: the book opens at the beginning rather than refusing to open.
    func testAPositionThatCannotBeResolvedStartsAtTheBeginning() async throws {
        let unresolvable =
            #"{"href":"nowhere.xhtml","type":"application/xhtml+xml","locations":{}}"#
        try serveMinimalEPUB(serverPosition: #"{"locator":\#(unresolvable)}"#)

        await model.load()

        XCTAssertNotNil(model.navigator)
        XCTAssertNil(model.errorMessage)
    }

    /// Nonsense in the stored row must not stop the book opening either -- the server keeps
    /// whatever the first client wrote and this one has no say in it.
    func testAStoredValueThatIsNotALocatorIsIgnored() async throws {
        try serveMinimalEPUB(serverPosition: #"{"locator":{"not":"a locator"}}"#)

        await model.load()

        XCTAssertNotNil(model.navigator)
        XCTAssertNil(model.errorMessage)
    }

    /// A page turn has to reach SQLite, and `flushSaves` has to be a real barrier -- closing the
    /// reader waits on it, so if it returned early the last page read would be lost.
    func testAPageTurnIsSavedLocally() async throws {
        try serveMinimalEPUB()
        await model.load()
        let navigator = try XCTUnwrap(model.navigator)
        let locator = try XCTUnwrap(
            LocatorBridge.locator(from: IshiJSON.decode(JSONValue.self,
                                                        from: Data(Self.locatorJSON().utf8)))
        )

        model.navigator(navigator, locationDidChange: locator)
        await model.flushSaves()

        let saved = await positions.localPosition(manifestURL: book.manifestURL)
        let round = try XCTUnwrap(saved.flatMap { LocatorBridge.locator(from: $0) })
        XCTAssertTrue(round.href.string.hasSuffix("chapter-2.xhtml"), round.href.string)
        XCTAssertEqual(round.locations.position, 2)
    }

    // MARK: - Contents

    /// `minimal.epub` has a real nav document, so the panel lists its two chapters rather than
    /// falling back to the reading order.
    func testTheContentsPanelIsBuiltFromTheBooksOwnNavDocument() async throws {
        try serveMinimalEPUB()

        await model.load()

        XCTAssertEqual(
            model.tableOfContents.map(\.title),
            ["The First Chapter", "The Second Chapter"]
        )
    }

    /// A jump has to be undoable, which means remembering where it started from. Nothing else
    /// records that -- turning back a page does not retrace a jump across the book.
    func testJumpingFromTheContentsPanelRemembersWhereItStarted() async throws {
        // Opened on a saved position, so there is somewhere to go back *to*. The navigator's own
        // `currentLocation` stays nil until its view loads when it was given no initial location,
        // which is why the model tracks the locator itself.
        try serveMinimalEPUB(serverPosition: #"{"locator":\#(Self.locatorJSON())}"#)
        await model.load()
        let origin = try XCTUnwrap(model.navigator?.currentLocation)
        let destination = try XCTUnwrap(model.tableOfContents.first)

        await model.go(to: destination)

        XCTAssertEqual(model.returnLocator, origin)
        // The panel closes itself: leaving it up over the page it just jumped to would hide the
        // only thing the jump was for.
        XCTAssertFalse(model.isShowingContents)
    }

    func testDismissingTheReturnBarLeavesTheReaderWhereItIs() async throws {
        try serveMinimalEPUB(serverPosition: #"{"locator":\#(Self.locatorJSON())}"#)
        await model.load()
        await model.go(to: try XCTUnwrap(model.tableOfContents.first))
        XCTAssertNotNil(model.returnLocator)
        let afterJump = model.navigator?.currentLocation

        model.dismissReturn()

        XCTAssertNil(model.returnLocator)
        XCTAssertEqual(model.navigator?.currentLocation, afterJump)
    }

    /// A book opened for the first time has nowhere to go back to, so a jump leaves no bar --
    /// rather than one that returns the reader to a position that was never theirs.
    func testAJumpWithNothingToReturnToLeavesNoBar() async throws {
        try serveMinimalEPUB()
        await model.load()

        await model.go(to: try XCTUnwrap(model.tableOfContents.last))

        XCTAssertNil(model.returnLocator)
    }

    /// The chapter title comes from the book's own table of contents, so it is known as soon as
    /// the book is open rather than only after the first page turn.
    func testTheChapterTitleIsKnownOnOpen() async throws {
        try serveMinimalEPUB(serverPosition: #"{"locator":\#(Self.locatorJSON())}"#)

        await model.load()

        XCTAssertEqual(model.chapterTitle, "The Second Chapter")
    }

    // MARK: - Chrome

    /// Visible on arrival, deliberately unlike Android: iOS has no back button, and the
    /// navigator's web view eats horizontal swipes, so the close button has to be on screen when
    /// the reader opens.
    func testTheChromeStartsVisibleAndToggles() {
        XCTAssertTrue(model.isChromeVisible)

        model.toggleChrome()
        XCTAssertFalse(model.isChromeVisible)

        model.toggleChrome()
        XCTAssertTrue(model.isChromeVisible)
    }

    // MARK: - Settings

    /// Settings saved while reading one book have to be there for the next one. The sheet writes
    /// through `model.settings`, so this is the whole persistence path end to end.
    func testChangingSettingsPersistsThem() async throws {
        try serveMinimalEPUB()
        await model.load()

        model.settings.theme = .dark
        model.settings.fontSize = 1.6

        XCTAssertEqual(
            ReaderPreferencesStore(defaults: defaults).settings(),
            ReaderSettings(theme: .dark, fontSize: 1.6)
        )
    }

    /// And a book opened afterwards starts in them, rather than at the defaults with the stored
    /// value only taking effect on the first change.
    func testStoredSettingsAreAppliedWhenTheBookOpens() async throws {
        ReaderPreferencesStore(defaults: defaults)
            .save(ReaderSettings(theme: .dark, fontSize: 1.5, columnCount: .one))
        try serveMinimalEPUB()

        await model.load()

        XCTAssertEqual(model.settings.fontSize, 1.5)
        let navigator = try XCTUnwrap(model.navigator)
        XCTAssertEqual(navigator.settings.fontSize, 1.5)
        XCTAssertEqual(navigator.settings.columnCount, .one)
        XCTAssertEqual(navigator.settings.theme, .dark)
    }

    /// The point of the live sheet: a change reaches the open navigator, not just the store.
    func testAChangeReachesTheOpenNavigator() async throws {
        try serveMinimalEPUB()
        await model.load()
        let navigator = try XCTUnwrap(model.navigator)
        XCTAssertNotEqual(navigator.settings.fontSize, 2.0)

        model.settings.fontSize = 2.0

        XCTAssertEqual(navigator.settings.fontSize, 2.0)
        // The same navigator, because a CSS change must not throw away the reader's place.
        XCTAssertTrue(model.navigator === navigator)
    }

    /// Writing the same value back must not rebuild anything or touch the store -- the sliders
    /// emit continuously while being dragged.
    func testWritingAnUnchangedValueDoesNothing() async throws {
        try serveMinimalEPUB()
        await model.load()
        let navigator = try XCTUnwrap(model.navigator)

        model.settings = model.settings

        XCTAssertTrue(model.navigator === navigator)
        XCTAssertFalse(model.isSettingsModified)
    }

    /// The vertical margin is the one setting that cannot be submitted to a live navigator: it is
    /// a content inset, and the spread views only read those when a spread loads. So this one
    /// rebuilds -- and the rebuild has to land on the same page, which is the part worth pinning.
    func testTheVerticalMarginRebuildsTheNavigatorAndKeepsThePlace() async throws {
        try serveMinimalEPUB(serverPosition: #"{"locator":\#(Self.locatorJSON())}"#)
        await model.load()
        let first = try XCTUnwrap(model.navigator)
        let before = first.currentLocation
        XCTAssertNotNil(before)
        let requests = StubURLProtocol.received.count

        model.settings.verticalMargin = 24

        let second = try XCTUnwrap(model.navigator)
        XCTAssertFalse(second === first, "the navigator should have been rebuilt")
        XCTAssertEqual(second.currentLocation?.href.string, before?.href.string)
        // Rebuilt from the publication already in hand: no second download, no re-parse.
        XCTAssertEqual(StubURLProtocol.received.count, requests)
    }

    /// Reset has to put every field back, not only the ones the sheet happens to show.
    func testResettingReturnsToTheDefaults() async throws {
        try serveMinimalEPUB()
        await model.load()
        model.settings = ReaderSettings(
            theme: .contrast1,
            fontFamily: .monospace,
            fontSize: 3.0,
            publisherStyles: true,
            layout: .scrolled,
            verticalMargin: 40
        )
        XCTAssertTrue(model.isSettingsModified)

        model.resetSettings()

        XCTAssertEqual(model.settings, ReaderSettings())
        XCTAssertFalse(model.isSettingsModified)
        XCTAssertEqual(ReaderPreferencesStore(defaults: defaults).settings(), ReaderSettings())
    }

    /// A settings change before the book is open must still be stored. The sheet cannot be
    /// reached then, but a failed load leaves the model alive and retryable.
    func testSettingsCanBeChangedBeforeTheBookIsOpen() {
        model.settings.fontSize = 1.3

        XCTAssertNil(model.navigator)
        XCTAssertEqual(ReaderPreferencesStore(defaults: defaults).settings().fontSize, 1.3)
    }

    // MARK: - Scrubbing

    /// A slider that cannot navigate is worse than no slider, so it stays away until Readium's
    /// position list exists.
    func testThereIsNothingToScrubBeforeTheBookIsOpen() {
        XCTAssertFalse(model.canScrub)
    }

    func testAnOpenBookCanBeScrubbed() async throws {
        try serveMinimalEPUB()

        await model.load()

        XCTAssertTrue(model.canScrub)
    }

    func testTheThumbFollowsTheDrag() async throws {
        try serveMinimalEPUB()
        await model.load()

        model.scrub(to: 0.75)

        XCTAssertEqual(model.scrubValue, 0.75)
    }

    func testADragOutsideTheTrackIsClamped() async throws {
        try serveMinimalEPUB()
        await model.load()

        model.scrub(to: 1.4)
        XCTAssertEqual(model.scrubValue, 1)

        model.scrub(to: -0.2)
        XCTAssertEqual(model.scrubValue, 0)
    }

    /// Releasing navigates and hands the thumb back to the book, so it tracks reading again
    /// rather than staying where it was left.
    func testReleasingTheScrubBarNavigatesAndLetsGo() async throws {
        try serveMinimalEPUB()
        await model.load()
        model.scrub(to: 1)

        await model.commitScrub()

        XCTAssertNil(model.scrubFraction)
    }

    /// A scrub leaves no return bar. That bar is for a navigation the reader cannot undo by
    /// turning back a page; a scrub is a gesture they can simply reverse -- and Android draws the
    /// same line, recording a return point for the contents and annotation panels only.
    func testAScrubLeavesNoReturnBar() async throws {
        try serveMinimalEPUB()
        await model.load()
        model.scrub(to: 0.9)

        await model.commitScrub()

        XCTAssertNil(model.returnLocator)
    }

    /// A release with no drag behind it -- a tap on the thumb, say -- must not navigate anywhere.
    func testReleasingWithoutDraggingDoesNothing() async throws {
        try serveMinimalEPUB()
        await model.load()

        await model.commitScrub()

        XCTAssertNil(model.scrubFraction)
        XCTAssertNil(model.returnLocator)
    }
}
