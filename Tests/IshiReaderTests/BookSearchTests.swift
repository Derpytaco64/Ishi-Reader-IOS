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

    /// `localizedCaseInsensitiveContains` also folds diacritics for the current locale, which is
    /// right for a library holding non-English titles -- searching "bronte" should find "Brontë".
    func testDiacriticsAreFolded() {
        let accented = [book("Jane Eyre", author: "Charlotte Brontë")]
        XCTAssertEqual(accented.matching("bronte").count, 1)
    }

    func testSearchesTheRealCapturedLibrary() throws {
        let books = try Fixture.decode(BooksResponse.self, from: "books.json").books
        let author = try XCTUnwrap(books.first?.author)
        XCTAssertFalse(books.matching(author).isEmpty)
        XCTAssertTrue(books.matching("a string no scrubbed fixture contains").isEmpty)
    }
}
