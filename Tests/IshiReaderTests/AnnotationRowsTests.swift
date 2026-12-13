import XCTest
import ReadiumShared
@testable import IshiReader

/// The panel's rows: what is in the list, in what order, and what each one says about where it is.
///
/// Pure arithmetic over three stored lists, which is exactly the part worth testing headlessly --
/// a sort that reads correctly in code and comes out as creation order on screen is invisible
/// until someone scrolls a real book's worth of highlights.
final class AnnotationRowsTests: XCTestCase {

    // MARK: - Fixtures

    /// `type` is not optional padding: `Locator(json:)` requires both `href` and `type`, and
    /// without it every locator here would come back nil and every row would look unjumpable.
    ///
    /// Spelled `IshiReader.JSONValue`, because this file imports `ReadiumShared` for `Locator` and
    /// that module has a `JSONValue` of its own. Inside the app module the bare name resolves to
    /// the app's -- `LocatorBridge` has a comment about the two being unrelated -- but here it is
    /// genuinely ambiguous.
    private func locator(
        href: String = "chapter1.xhtml",
        position: Int? = nil,
        totalProgression: Double? = nil,
        progression: Double? = nil,
        quote: String? = nil
    ) -> IshiReader.JSONValue {
        var locations: [String: IshiReader.JSONValue] = [:]
        if let position { locations["position"] = .int(position) }
        if let totalProgression { locations["totalProgression"] = .double(totalProgression) }
        if let progression { locations["progression"] = .double(progression) }

        var object: [String: IshiReader.JSONValue] = [
            "href": .string(href),
            "type": .string("application/xhtml+xml"),
        ]
        if !locations.isEmpty { object["locations"] = .object(locations) }
        if let quote { object["text"] = .object(["highlight": .string(quote)]) }
        return .object(object)
    }

    private func highlight(
        _ id: String,
        position: Int? = nil,
        color: String = "yellow",
        chapterTitle: String? = "Chapter One",
        quote: String? = "a sentence"
    ) -> StoredHighlight {
        StoredHighlight(
            id: id,
            locator: locator(position: position, quote: quote),
            color: color,
            createdAt: 1_765_000_000_000,
            chapterTitle: chapterTitle
        )
    }

    private func bookmark(_ id: String, position: Int? = nil) -> StoredBookmark {
        StoredBookmark(
            id: id,
            locator: locator(position: position),
            createdAt: 1_765_000_000_000,
            chapterTitle: "Chapter One"
        )
    }

    private func note(_ id: String, position: Int? = nil, text: String = "a thought") -> StoredNote {
        StoredNote(
            id: id,
            locator: locator(position: position),
            text: text,
            createdAt: 1_765_000_000_000,
            chapterTitle: "Chapter One"
        )
    }

    // MARK: - Order

    /// Book order, not creation order. The three are deliberately created in the reverse of their
    /// position order, so a build that merely concatenated the lists would pass nothing here.
    func testRowsComeOutInBookOrder() {
        let rows = AnnotationRows.rows(
            highlights: [highlight("h", position: 30)],
            bookmarks: [bookmark("b", position: 10)],
            notes: [note("n", position: 20)]
        )

        XCTAssertEqual(rows.map(\.id), ["b", "n", "h"])
    }

    func testTotalProgressionBreaksATieOnPosition() {
        let early = StoredBookmark(
            id: "early",
            locator: locator(position: 5, totalProgression: 0.1),
            createdAt: 1
        )
        let late = StoredBookmark(
            id: "late",
            locator: locator(position: 5, totalProgression: 0.9),
            createdAt: 1
        )

        let rows = AnnotationRows.rows(highlights: [], bookmarks: [late, early], notes: [])
        XCTAssertEqual(rows.map(\.id), ["early", "late"])
    }

    func testTheToggleReversesBookOrderRatherThanSortingByTime() {
        let rows = AnnotationRows.rows(
            highlights: [highlight("h", position: 30)],
            bookmarks: [bookmark("b", position: 10)],
            notes: [note("n", position: 20)],
            descending: true
        )

        XCTAssertEqual(rows.map(\.id), ["h", "n", "b"])
    }

    /// Two annotations on the same spot must not swap places between one opening of the panel and
    /// the next, which an unstable sort would let them do.
    func testTwoAnnotationsOnTheSameSpotKeepAFixedOrder() {
        let a = bookmark("a", position: 7)
        let b = bookmark("b", position: 7)

        let first = AnnotationRows.rows(highlights: [], bookmarks: [a, b], notes: [])
        let second = AnnotationRows.rows(highlights: [], bookmarks: [b, a], notes: [])

        XCTAssertEqual(first.map(\.id), second.map(\.id))
    }

    // MARK: - Filtering

    func testEachFilterShowsOnlyItsOwnKind() {
        let lists = (
            highlights: [highlight("h")],
            bookmarks: [bookmark("b")],
            notes: [note("n")]
        )

        for (filter, expected) in [
            (AnnotationFilter.all, ["b", "h", "n"]),
            (.highlights, ["h"]),
            (.bookmarks, ["b"]),
            (.notes, ["n"]),
        ] {
            let rows = AnnotationRows.rows(
                highlights: lists.highlights,
                bookmarks: lists.bookmarks,
                notes: lists.notes,
                filter: filter
            )
            XCTAssertEqual(Set(rows.map(\.id)), Set(expected), "filter: \(filter.rawValue)")
        }
    }

    // MARK: - What a row carries

    func testAHighlightCarriesItsColourAndItsQuote() throws {
        let rows = AnnotationRows.rows(
            highlights: [highlight("h", color: "purple", quote: "the passage itself")],
            bookmarks: [],
            notes: []
        )

        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.color, .purple)
        XCTAssertEqual(row.quote, "the passage itself")
        XCTAssertTrue(row.canJump)
    }

    /// A colour this build does not know -- a hex from some client with a free picker -- reads as
    /// the default rather than leaving the row with no swatch at all.
    func testAnUnknownColourFallsBackRatherThanVanishing() throws {
        let rows = AnnotationRows.rows(
            highlights: [highlight("h", color: "#ABCDEF")],
            bookmarks: [],
            notes: []
        )
        XCTAssertEqual(try XCTUnwrap(rows.first).color, .fallback)
    }

    /// Listed, so the reader can see it and delete it, but not jumpable -- there is nowhere to go.
    func testARowWithAnUnreadableLocatorIsStillListed() throws {
        let broken = StoredBookmark(id: "broken", locator: .string("not a locator"), createdAt: 1)

        let rows = AnnotationRows.rows(highlights: [], bookmarks: [broken], notes: [])

        XCTAssertEqual(rows.map(\.id), ["broken"])
        XCTAssertFalse(try XCTUnwrap(rows.first).canJump)
    }

    // MARK: - Chapter titles

    func testAStoredChapterTitleIsKept() throws {
        let rows = AnnotationRows.rows(
            highlights: [highlight("h", chapterTitle: "Chapter Four")],
            bookmarks: [],
            notes: [],
            chapterTitleFor: { _ in "Resolved Live" }
        )
        XCTAssertEqual(try XCTUnwrap(rows.first).chapterTitle, "Chapter Four")
    }

    /// Annotations written before chapter titles were resolved at creation time -- or by a client
    /// that stored none -- heal themselves the next time the panel is opened.
    func testAMissingOrBlankChapterTitleIsReResolved() throws {
        for stored in [nil, "", "   "] {
            let rows = AnnotationRows.rows(
                highlights: [highlight("h", chapterTitle: stored)],
                bookmarks: [],
                notes: [],
                chapterTitleFor: { _ in "Resolved Live" }
            )
            XCTAssertEqual(
                try XCTUnwrap(rows.first).chapterTitle,
                "Resolved Live",
                "stored: \(String(describing: stored))"
            )
        }
    }

    func testWithNoPublicationToAskNothingIsInvented() throws {
        let rows = AnnotationRows.rows(
            highlights: [highlight("h", chapterTitle: nil)],
            bookmarks: [],
            notes: []
        )
        XCTAssertNil(try XCTUnwrap(rows.first).chapterTitle)
    }

    // MARK: - Where a row says it is

    private func readiumLocator(position: Int?, totalProgression: Double?) -> Locator {
        Locator(
            href: AnyURL(string: "chapter1.xhtml")!,
            mediaType: .xhtml,
            locations: Locator.Locations(
                progression: nil,
                totalProgression: totalProgression,
                position: position
            )
        )
    }

    /// The measured page wins over Readium's coarse position for the reason the footer documents:
    /// chapters vary in length, so the two genuinely disagree, and a panel disagreeing with the
    /// footer about the same annotation reads as broken.
    func testAMeasuredPageCountIsPreferredToTheCoarsePositions() {
        let locator = readiumLocator(position: 40, totalProgression: 0.5)
        let measured = DynamicPageCount(
            isLoading: false,
            totalPages: 300,
            resourceStartPages: ["chapter1.xhtml": 100],
            resourcePageCounts: ["chapter1.xhtml": 20]
        )

        // 100, not 40: the locator sits at the start of a resource whose measured pages begin
        // there, where the coarse count would have called it position 40 of 80.
        XCTAssertEqual(
            AnnotationRows.locationLabel(locator: locator, totalPositions: 80, pageCount: measured),
            "100 of 300"
        )
    }

    func testWithNoSweepTheCoarsePositionIsUsed() {
        XCTAssertEqual(
            AnnotationRows.locationLabel(
                locator: readiumLocator(position: 40, totalProgression: 0.5),
                totalPositions: 80,
                pageCount: nil
            ),
            "40 of 80"
        )
    }

    func testWithNeitherItFallsBackToThePercent() {
        XCTAssertEqual(
            AnnotationRows.locationLabel(
                locator: readiumLocator(position: nil, totalProgression: 0.253),
                totalPositions: nil,
                pageCount: nil
            ),
            formatPercent(0.253)
        )
    }

    func testAnUnreadableLocatorHasNoLocationToReport() {
        XCTAssertNil(
            AnnotationRows.locationLabel(locator: nil, totalPositions: 80, pageCount: nil)
        )
    }
}
