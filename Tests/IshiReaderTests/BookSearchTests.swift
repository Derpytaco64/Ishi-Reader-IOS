import XCTest
@testable import IshiReader

/// Search runs entirely on the already-fetched library -- there is no server search endpoint --
/// so this predicate *is* the search feature, and it has to match the website's exactly or the
/// same query gives different answers on different clients.
final class BookSearchTests: XCTestCase {

    private func book(
        _ title: String,
        author: String = "Author",
        series: String? = nil,
        tags: [String] = []
    ) -> Book {
        Book(
            title: title,
            author: author,
            cover: "",
            url: "/read/manifest/\(title)",
            series: series.map { BookSeries(name: $0) },
            tags: tags
        )
    }

    private var library: [Book] {
        [
            book("The Left Hand of Darkness", author: "Ursula K. Le Guin", tags: ["sci-fi"]),
            book("Witch Hat Atelier 1", author: "Kamome Shirahama", series: "Witch Hat Atelier"),
            book("A Wizard of Earthsea", author: "Ursula K. Le Guin", tags: ["fantasy", "classic"]),
        ]
    }

    /// A blank query returns nothing, not everything. This drives a results view, where the whole
    /// library under an empty field would read as "no matches among 504 books".
    func testABlankQueryMatchesNothing() {
        XCTAssertEqual(library.matching("").count, 0)
        XCTAssertEqual(library.matching("   ").count, 0)
        XCTAssertEqual(library.matching("\n\t").count, 0)
    }

    func testMatchesTitleSubstringsCaseInsensitively() {
        XCTAssertEqual(library.matching("darkness").map(\.title), ["The Left Hand of Darkness"])
        XCTAssertEqual(library.matching("EARTHSEA").map(\.title), ["A Wizard of Earthsea"])
        XCTAssertEqual(library.matching("hand of").map(\.title), ["The Left Hand of Darkness"])
    }

    func testMatchesAuthor() {
        XCTAssertEqual(library.matching("le guin").count, 2)
    }

    /// Series is searchable because a reader looking for "Witch Hat" means the series, and only
    /// the first volume happens to have it in the title.
    func testMatchesSeriesName() {
        let volumeTwo = Book(
            title: "Volume 2",
            author: "Kamome Shirahama",
            cover: "",
            url: "/read/manifest/v2",
            series: BookSeries(name: "Witch Hat Atelier", position: 2)
        )
        XCTAssertEqual((library + [volumeTwo]).matching("witch hat").count, 2)
    }

    func testMatchesAnyTag() {
        XCTAssertEqual(library.matching("fantasy").map(\.title), ["A Wizard of Earthsea"])
        XCTAssertEqual(library.matching("classic").map(\.title), ["A Wizard of Earthsea"])
    }

    /// The four fields are OR-combined, and a book matching on two of them appears once.
    func testABookMatchingSeveralFieldsIsNotDuplicated() {
        let matches = library.matching("Earthsea")
        XCTAssertEqual(matches.count, 1)
    }

    func testNoMatchesIsAnEmptyResultNotAnError() {
        XCTAssertTrue(library.matching("dune").isEmpty)
    }

    /// Surrounding whitespace is trimmed, which matters because an iOS keyboard happily
    /// autocompletes a trailing space onto a search term.
    func testQueriesAreTrimmed() {
        XCTAssertEqual(library.matching("  darkness  ").count, 1)
    }

    /// Accents are folded, which the website and Android do *not* do -- a deliberate divergence.
    /// A search is a local read-only view, so a broader match can only show the user a book they
    /// were looking for; nothing is written and no client can end up disagreeing about a stored
    /// value. `localizedCaseInsensitiveContains` would not have done this, which CI caught.
    func testDiacriticsAreFolded() {
        let accented = [book("Jane Eyre", author: "Charlotte Bront\u{00EB}")]
        XCTAssertEqual(accented.matching("bronte").count, 1)
        XCTAssertEqual(accented.matching("Bront\u{00EB}").count, 1, "and the accented spelling too")
    }

    /// Japanese titles are common in this library and must not be mangled by the folding above.
    func testNonLatinScriptsStillMatch() {
        let japanese = [book("\u{9B3C}\u{6EC5}\u{306E}\u{5203}", author: "\u{543E}\u{5CEF}\u{547C}\u{4E16}\u{6674}")]
        XCTAssertEqual(japanese.matching("\u{9B3C}\u{6EC5}").count, 1)
        XCTAssertEqual(japanese.matching("\u{543E}\u{5CEF}").count, 1)
    }

    func testSearchesTheRealCapturedLibrary() throws {
        let books = try Fixture.decode(BooksResponse.self, from: "books.json").books
        let author = try XCTUnwrap(books.first?.author)
        XCTAssertFalse(books.matching(author).isEmpty)
        XCTAssertTrue(books.matching("a string no scrubbed fixture contains").isEmpty)
    }
}
