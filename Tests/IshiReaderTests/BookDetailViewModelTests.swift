import XCTest
@testable import IshiReader

/// What the detail screen states about one book. Mostly presentation, which is exactly where a
/// wrong answer is least likely to crash and most likely to be believed -- a "#3.0" volume label
/// or a time-remaining figure computed off the wrong base reads as fact.
@MainActor
final class BookDetailViewModelTests: XCTestCase {

    private var database: IshiDatabase!
    private var api: APIClient!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        api = try await makeStubbedAPIClient()
    }

    override func tearDown() {
        StubURLProtocol.reset()
        api = nil
        database = nil
        super.tearDown()
    }

    private func detail(_ book: Book) -> BookDetailViewModel {
        BookDetailViewModel(
            book: book,
            positions: PositionRepository(api: api, database: database),
            annotations: AnnotationsRepository(api: api, database: database),
            api: api
        )
    }

    private func book(
        title: String = "A Book",
        isAudiobook: Bool = false,
        series: BookSeries? = nil,
        duration: Double? = nil,
        addedAt: Double? = nil,
        publisher: String? = nil,
        published: String? = nil,
        modified: String? = nil,
        fileSize: String? = nil
    ) -> Book {
        Book(
            title: title,
            author: "Author",
            cover: "",
            url: "/read/manifest/detail",
            rendition: isAudiobook ? "Audiobook" : nil,
            isAudiobook: isAudiobook,
            addedAt: addedAt,
            series: series,
            publisher: publisher,
            published: published,
            modified: modified,
            fileSize: fileSize,
            duration: duration
        )
    }

    // MARK: - Progress

    func testProgressComesFromTheServersPositionOnAFreshDevice() async {
        StubURLProtocol.route([
            "/api/userdata/position": StubURLProtocol.ok(
                #"{"locator":{"locations":{"totalProgression":0.423}}}"#
            ),
        ])
        let model = detail(book())

        await model.refresh()

        XCTAssertEqual(model.percentRead, 42.3)
    }

    /// No position anywhere means the dial is hidden, not drawn at zero: a ring at 0% on a book
    /// nobody has opened is noise.
    func testABookNeverOpenedHasNoProgressAtAll() async {
        StubURLProtocol.route(["/api/userdata/position": StubURLProtocol.ok("{}")])
        let model = detail(book())

        await model.refresh()

        XCTAssertNil(model.percentRead)
    }

    func testAnUnreachableServerLeavesTheCachedProgressShowing() async throws {
        let target = book()
        try await database.writer.write { database in
            try PositionRecord.saving(
                manifestUrl: target.manifestURL,
                locator: .object(["locations": .object(["totalProgression": .double(0.6)])]),
                pendingSync: false
            ).upsert(database)
        }
        StubURLProtocol.route(["/api/userdata/position": StubURLProtocol.unreachable()])
        let model = detail(target)

        await model.refresh()

        XCTAssertEqual(model.percentRead, 60)
    }

    /// The page-accurate figure the reader persists alongside a position beats the locator's
    /// coarser one, so this screen's dial can never disagree with the cover's progress border.
    func testTheExactPercentCacheWins() async throws {
        let target = book()
        let positions = PositionRepository(api: api, database: database)
        await positions.savePosition(
            manifestURL: target.manifestURL,
            locator: .object(["locations": .object(["totalProgression": .double(0.5)])])
        )
        await positions.saveExactPercent(manifestURL: target.manifestURL, percent: 48.2)
        StubURLProtocol.route(["/api/userdata/position": StubURLProtocol.ok("{}")])

        let model = BookDetailViewModel(
            book: target,
            positions: positions,
            annotations: AnnotationsRepository(api: api, database: database),
            api: api
        )
        await model.refresh()

        XCTAssertEqual(model.percentRead, 48.2)
    }

    // MARK: - Series label

    /// A whole-numbered volume reads as "#3". The position is stored as a double, so the naive
    /// interpolation would print "#3.0" on every book in the library.
    func testAWholeNumberedVolumeHasNoDecimalPoint() {
        let model = detail(book(series: BookSeries(name: "Atelier", position: 3)))
        XCTAssertEqual(model.seriesLabel, "Atelier #3")
    }

    /// A half-numbered side story is a real thing in the libraries this app reads, so the decimal
    /// has to survive where there is one.
    func testAHalfVolumeKeepsItsDecimal() {
        let model = detail(book(series: BookSeries(name: "Atelier", position: 3.5)))
        XCTAssertEqual(model.seriesLabel, "Atelier #3.5")
    }

    func testAVolumeWithNoPositionIsJustTheSeriesName() {
        let model = detail(book(series: BookSeries(name: "Atelier", position: nil)))
        XCTAssertEqual(model.seriesLabel, "Atelier")
    }

    func testAStandaloneBookHasNoSeriesLabel() {
        XCTAssertNil(detail(book()).seriesLabel)
    }

    // MARK: - Chips

    func testTheChipsCoverEveryFieldTheServerSent() {
        let model = detail(
            book(
                addedAt: 1_733_000_000_000,
                publisher: "Sample Publisher",
                published: "2019-04-02",
                modified: "2024-11-30",
                fileSize: "4.2 MB"
            )
        )
        let chips = model.metadataChips

        XCTAssertTrue(chips.contains("Published: Apr 2, 2019"), "\(chips)")
        XCTAssertTrue(chips.contains("Last modified: Nov 30, 2024"), "\(chips)")
        XCTAssertTrue(chips.contains("Publisher: Sample Publisher"), "\(chips)")
        XCTAssertTrue(chips.contains("Size: 4.2 MB"), "\(chips)")
        XCTAssertTrue(chips.contains { $0.hasPrefix("Added: ") }, "\(chips)")
    }

    /// The website renders both manifest dates in this one calibre-style format, so showing them
    /// raw made the same book read differently depending on which client opened it -- and put
    /// three date formats in one chip row, next to a formatted "Added".
    ///
    /// Formatted in UTC, which this case does not prove and the formatter states outright: a
    /// date-only value is serialized as midnight UTC, and rendering that in any timezone behind
    /// UTC would show the 19th.
    func testManifestDatesAreFormattedTheWayTheWebsiteFormatsThem() {
        let chips = detail(book(published: "2019-05-20T00:00:00Z")).metadataChips
        XCTAssertTrue(chips.contains("Published: May 20, 2019"), "\(chips)")
    }

    /// All an M4B tag carries. Parsing it would invent a January 1st the file never claimed.
    func testABareYearIsShownAsItIs() {
        let chips = detail(book(published: "2007")).metadataChips
        XCTAssertTrue(chips.contains("Published: 2007"), "\(chips)")
    }

    /// The website's formatter returns null and the chip disappears; a chip reading
    /// "Published: not a date" would be this client inventing a fact.
    func testAnUnparseableDateIsDropped() {
        let chips = detail(book(published: "sometime in the nineties")).metadataChips
        XCTAssertFalse(chips.contains { $0.hasPrefix("Published:") }, "\(chips)")
    }

    func testAbsentFieldsProduceNoChips() {
        XCTAssertTrue(detail(book()).metadataChips.isEmpty)
    }

    /// Empty strings are what the server sends for an unset field, and "Publisher: " is worse
    /// than no chip at all.
    func testEmptyStringsProduceNoChips() {
        let model = detail(book(publisher: "", published: "", modified: "", fileSize: ""))
        XCTAssertTrue(model.metadataChips.isEmpty, "\(model.metadataChips)")
    }

    func testAnAudiobooksLengthIsAChip() {
        let model = detail(book(isAudiobook: true, duration: 3_725))
        XCTAssertTrue(model.metadataChips.contains("Length: 1h 2m 5s"), "\(model.metadataChips)")
    }

    /// Zero is a real answer from the server and an uninformative one, dropped the same way the
    /// website's own truthiness check drops it.
    func testAZeroLengthIsNotAChip() {
        let model = detail(book(isAudiobook: true, duration: 0))
        XCTAssertFalse(model.metadataChips.contains { $0.hasPrefix("Length:") })
    }

    // MARK: - Audiobook time remaining

    /// Exact, not estimated: audio has a known duration, so there is no words-per-minute guess in
    /// this figure the way there is for text.
    func testTimeRemainingIsTheDurationNotYetListenedTo() async {
        StubURLProtocol.route([
            "/api/userdata/position": StubURLProtocol.ok(
                #"{"locator":{"locations":{"totalProgression":0.25}}}"#
            ),
        ])
        let model = detail(book(isAudiobook: true, duration: 4_000))

        await model.refresh()

        XCTAssertEqual(model.percentRead, 25)
        XCTAssertEqual(model.timeRemaining, formatDuration(3_000))
    }

    func testAnEbookHasNoTimeRemaining() async {
        StubURLProtocol.route([
            "/api/userdata/position": StubURLProtocol.ok(
                #"{"locator":{"locations":{"totalProgression":0.25}}}"#
            ),
        ])
        let model = detail(book(duration: 4_000))
        await model.refresh()
        XCTAssertNil(model.timeRemaining, "a page count is not a clock")
    }

    func testAnAudiobookWithNoProgressHasNoTimeRemaining() async {
        StubURLProtocol.route(["/api/userdata/position": StubURLProtocol.ok("{}")])
        let model = detail(book(isAudiobook: true, duration: 4_000))
        await model.refresh()
        XCTAssertNil(model.timeRemaining)
    }

    // MARK: - Odds and ends

    func testThePrimaryActionSaysWhatItWillDo() {
        XCTAssertEqual(detail(book()).primaryActionTitle, "Read")
        XCTAssertEqual(detail(book(isAudiobook: true)).primaryActionTitle, "Play")
    }

    func testTheCoverURLIsMadeAbsolute() async {
        StubURLProtocol.route(["/api/userdata/position": StubURLProtocol.ok("{}")])
        let withCover = Book(title: "T", author: "A", cover: "/api/covers/x.jpg", url: "u")
        let model = detail(withCover)

        await model.refresh()

        XCTAssertEqual(model.coverURL?.absoluteString, "https://ishi.example.test/api/covers/x.jpg")
    }

    func testAnEmptyCoverPathHasNoURL() async {
        StubURLProtocol.route(["/api/userdata/position": StubURLProtocol.ok("{}")])
        let model = detail(book())
        await model.refresh()
        XCTAssertNil(model.coverURL)
    }
}
