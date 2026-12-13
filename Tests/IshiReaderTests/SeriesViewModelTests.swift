import XCTest
@testable import IshiReader

/// The series grid groups the library by (series name, format) and drills into one group. The
/// grouping key is the interesting part: it is also what library-prefs stores AniList links
/// under, so a disagreement here would mis-attribute a tracking link to the wrong edition.
@MainActor
final class SeriesViewModelTests: XCTestCase {

    private func volume(
        _ series: String?,
        _ position: Double?,
        title: String? = nil,
        audiobook: Bool = false,
        comic: Bool = false
    ) -> Book {
        Book(
            title: title ?? "\(series ?? "Standalone") \(position.map { String($0) } ?? "-")",
            author: "Author",
            cover: "",
            url: "/read/manifest/\(series ?? "none")-\(position.map { String($0) } ?? "x")-\(audiobook ? "a" : "e")",
            rendition: comic ? "Comic" : (audiobook ? "Audiobook" : nil),
            isAudiobook: audiobook,
            series: series.map { BookSeries(name: $0, position: position) }
        )
    }

    // MARK: - The key

    /// The string itself matters, not just the grouping it produces: the website writes this exact
    /// key into library-prefs, and the Android build reads it back.
    func testTheSeriesKeyMatchesTheWebsitesFormatExactly() {
        XCTAssertEqual(seriesKey(name: "Witch Hat Atelier", isAudiobook: false), "Witch Hat Atelier::ebook")
        XCTAssertEqual(seriesKey(name: "Witch Hat Atelier", isAudiobook: true), "Witch Hat Atelier::audiobook")
    }

    func testAnEbookAndAnAudiobookSeriesAreSeparateSlots() {
        let slots = SeriesViewModel.slots(from: [
            volume("Dungeon", 1),
            volume("Dungeon", 2),
            volume("Dungeon", 1, audiobook: true),
        ])

        XCTAssertEqual(slots.count, 2)
        XCTAssertEqual(Set(slots.map(\.isAudiobook)), [false, true])
        XCTAssertEqual(slots.first { !$0.isAudiobook }?.books.count, 2)
        XCTAssertEqual(slots.first { $0.isAudiobook }?.books.count, 1)
    }

    func testBooksWithNoSeriesAreNotSlots() {
        let slots = SeriesViewModel.slots(from: [volume(nil, nil), volume("Real", 1)])
        XCTAssertEqual(slots.map(\.name), ["Real"])
    }

    // MARK: - The fan

    /// The fan shows the first three volumes by position. It is how a series is recognised in the
    /// grid, so volume one has to be the centre cover.
    func testTheFanIsTheFirstThreeVolumesInOrder() throws {
        let slots = SeriesViewModel.slots(from: [
            volume("Atelier", 3), volume("Atelier", 1), volume("Atelier", 4), volume("Atelier", 2),
        ])
        let slot = try XCTUnwrap(slots.first)

        XCTAssertEqual(slot.center.series?.position, 1)
        XCTAssertEqual(slot.left?.series?.position, 2)
        XCTAssertEqual(slot.right?.series?.position, 3)
    }

    /// An unnumbered extra -- an artbook, a one-shot -- must not become the cover the whole series
    /// is recognised by, so a missing position sorts last rather than first.
    func testAVolumeWithNoPositionSortsLast() throws {
        let slots = SeriesViewModel.slots(from: [
            volume("Atelier", nil, title: "Artbook"),
            volume("Atelier", 1, title: "Volume 1"),
        ])
        let slot = try XCTUnwrap(slots.first)

        XCTAssertEqual(slot.center.title, "Volume 1")
        XCTAssertEqual(slot.left?.title, "Artbook")
    }

    /// Two volumes sharing a position -- which the server permits -- must come out in the same
    /// order every reload, or the fan reshuffles at random.
    func testTiedPositionsBreakOnTitleSoTheFanIsStable() throws {
        let books = [
            volume("Atelier", 1, title: "Beta"),
            volume("Atelier", 1, title: "Alpha"),
        ]
        for _ in 0..<5 {
            let slot = try XCTUnwrap(SeriesViewModel.slots(from: books).first)
            XCTAssertEqual(slot.center.title, "Alpha")
        }
    }

    func testAOneVolumeSeriesHasNoSideCovers() throws {
        let slot = try XCTUnwrap(SeriesViewModel.slots(from: [volume("Solo", 1)]).first)
        XCTAssertNil(slot.left)
        XCTAssertNil(slot.right)
    }

    func testSlotsAreOrderedBySeriesName() {
        let slots = SeriesViewModel.slots(from: [
            volume("Zebra", 1), volume("apple", 1), volume("Mango", 1),
        ])
        XCTAssertEqual(slots.map(\.name), ["apple", "Mango", "Zebra"])
    }

    /// Both editions of one series carry the same name, so sorting on the name alone left their
    /// order to a dictionary whose iteration is seeded per process: the two swapped places
    /// between launches, and two consecutive screenshot runs laid the same grid out differently.
    func testTheTwoEditionsOfOneSeriesKeepAFixedOrder() {
        let books = [volume("Dungeon", 1, audiobook: true), volume("Dungeon", 1)]

        for input in [books, books.reversed()] {
            let slots = SeriesViewModel.slots(from: Array(input))
            XCTAssertEqual(slots.map(\.title), ["Dungeon", "Dungeon (Audiobook)"])
        }
    }

    /// The heading has to say which edition it is, since both can be on screen at once.
    func testAnAudiobookSlotSaysSoInItsTitle() {
        let slots = SeriesViewModel.slots(from: [volume("Dungeon", 1, audiobook: true)])
        XCTAssertEqual(slots.first?.title, "Dungeon (Audiobook)")
    }

    // MARK: - Filtering

    func testTheFormatFilterNarrowsTheGrid() {
        let model = SeriesViewModel.preview(books: SeriesViewModel.previewBooks)
        XCTAssertGreaterThan(model.slots.count, 2)

        model.formatFilter = .audiobooks
        XCTAssertTrue(model.slots.allSatisfy(\.isAudiobook))

        model.formatFilter = .manga
        XCTAssertTrue(model.slots.allSatisfy { $0.books.allSatisfy(\.isComic) })

        model.formatFilter = .books
        XCTAssertTrue(model.slots.allSatisfy { $0.books.allSatisfy { !$0.isAudiobook && !$0.isComic } })
    }

    /// Changing the filter out from under a drill-down has to fall back to the overview. Leaving
    /// the selection in place would show an empty series with a back button as the only way out.
    func testASelectionThatTheFilterRemovesFallsBackToTheOverview() {
        let model = SeriesViewModel.preview(books: SeriesViewModel.previewBooks)
        model.select(seriesKey(name: "Sample Series 6", isAudiobook: true))
        XCTAssertNotNil(model.selectedSlot)

        model.formatFilter = .books
        XCTAssertNil(model.selectedSeriesKey)
        XCTAssertNil(model.selectedSlot)
    }

    func testASelectionTheFilterKeepsSurvives() {
        let model = SeriesViewModel.preview(books: SeriesViewModel.previewBooks)
        let key = seriesKey(name: "Sample Series 6", isAudiobook: false)
        model.select(key)

        model.formatFilter = .books
        XCTAssertEqual(model.selectedSeriesKey, key)
    }

    func testTheEmptyMessageNamesTheFilter() {
        let model = SeriesViewModel.preview(books: [volume(nil, nil)])
        XCTAssertEqual(model.emptyMessage, "None of your books have series information yet.")

        model.formatFilter = .audiobooks
        XCTAssertEqual(model.emptyMessage, "None of your audiobooks have series information yet.")
    }

    func testAnErrorReplacesTheEmptyMessage() {
        let model = SeriesViewModel.preview(books: [], errorMessage: "Couldn't load your library.")
        XCTAssertNil(model.emptyMessage, "two different statements must not both be made at once")
    }

    // MARK: - Drilling down

    func testTheSelectedSeriesIsOrderedByPositionAndCanBeReversed() {
        let model = SeriesViewModel.preview(books: SeriesViewModel.previewBooks)
        model.select(seriesKey(name: "Sample Series 6", isAudiobook: false))

        let positions = model.selectedBooks.compactMap { $0.series?.position }
        XCTAssertEqual(positions, positions.sorted())

        model.sortDirection = .lastToFirst
        XCTAssertEqual(model.selectedBooks.compactMap { $0.series?.position }, positions.sorted(by: >))
    }

    /// Selecting by book is how the detail screen's series link and Home's Last Series Read shelf
    /// get here, and it has to land on the right *edition*.
    func testSelectingBySeriesOfABookPicksTheMatchingEdition() {
        let model = SeriesViewModel.preview(books: SeriesViewModel.previewBooks)
        let audiobook = try! XCTUnwrap(SeriesViewModel.previewBooks.first { $0.isAudiobook })

        model.select(seriesOf: audiobook)

        XCTAssertEqual(model.selectedSlot?.isAudiobook, true)
        XCTAssertTrue(model.selectedBooks.allSatisfy(\.isAudiobook))
    }

    func testSelectingBySeriesOfAStandaloneBookDoesNothing() {
        let model = SeriesViewModel.preview(books: SeriesViewModel.previewBooks)
        model.select(seriesOf: volume(nil, nil))
        XCTAssertNil(model.selectedSeriesKey)
    }

    /// Every volume in a selected series shares one format, so an audiobook series gets the
    /// square-cell treatment rather than letterboxing each square cover into a portrait slot.
    func testTheUniformSlotIsDroppedOnlyInsideAnAudiobookSeries() {
        let model = SeriesViewModel.preview(books: SeriesViewModel.previewBooks)
        XCTAssertTrue(model.usesUniformCoverSlot, "the overview is mixed")

        model.select(seriesKey(name: "Sample Series 6", isAudiobook: true))
        XCTAssertFalse(model.usesUniformCoverSlot)

        model.select(seriesKey(name: "Sample Series 6", isAudiobook: false))
        XCTAssertTrue(model.usesUniformCoverSlot)
    }

    // MARK: - Loading

    func testLoadingFallsBackToTheCacheWithoutReportingAnError() async throws {
        StubURLProtocol.reset()
        let database = try IshiDatabase.inMemory()
        let api = try await makeStubbedAPIClient()
        let model = SeriesViewModel(library: LibraryRepository(api: api, database: database), api: api)

        StubURLProtocol.route([
            "/api/books": StubURLProtocol.ok(String(decoding: try Fixture.data("books.json"), as: UTF8.self)),
        ])
        await model.load()
        let count = model.slots.count
        XCTAssertGreaterThan(count, 0, "the captured library has series in it")

        StubURLProtocol.route(["/api/books": StubURLProtocol.unreachable()])
        await model.load()

        XCTAssertEqual(model.slots.count, count)
        XCTAssertTrue(model.isStale)
        XCTAssertNil(model.errorMessage)
        StubURLProtocol.reset()
    }
}
