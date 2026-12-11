import XCTest
@testable import IshiReader

final class SortModeTests: XCTestCase {

    private func book(_ title: String, author: String = "Author", addedAt: Double? = nil) -> Book {
        Book(
            title: title,
            author: author,
            cover: "/c.jpg",
            url: "/read/manifest/\(title)",
            addedAt: addedAt
        )
    }

    func testDefaultMatchesTheWebsite() {
        XCTAssertEqual(defaultSortMode, .addedNewest)
        XCTAssertEqual(SortMode.allCases.count, 6)
    }

    /// Raw values are persisted in library-prefs and shared with the website, so they are part of
    /// the wire format, not an internal detail.
    func testRawValuesMatchTheServersSortModeStrings() {
        XCTAssertEqual(SortMode.addedNewest.rawValue, "addedNewest")
        XCTAssertEqual(SortMode.addedOldest.rawValue, "addedOldest")
        XCTAssertEqual(SortMode.titleAsc.rawValue, "titleAsc")
        XCTAssertEqual(SortMode.titleDesc.rawValue, "titleDesc")
        XCTAssertEqual(SortMode.authorAsc.rawValue, "authorAsc")
        XCTAssertEqual(SortMode.authorDesc.rawValue, "authorDesc")
    }

    func testTitleSort() {
        let books = [book("Beta"), book("alpha"), book("Gamma")]
        XCTAssertEqual(books.sorted(by: .titleAsc).map(\.title), ["alpha", "Beta", "Gamma"])
        XCTAssertEqual(books.sorted(by: .titleDesc).map(\.title), ["Gamma", "Beta", "alpha"])
    }

    func testAuthorSort() {
        let books = [
            book("x", author: "Nakamura"),
            book("y", author: "Abe"),
            book("z", author: "Zhang"),
        ]
        XCTAssertEqual(books.sorted(by: .authorAsc).map(\.author), ["Abe", "Nakamura", "Zhang"])
        XCTAssertEqual(books.sorted(by: .authorDesc).map(\.author), ["Zhang", "Nakamura", "Abe"])
    }

    func testAddedSort() {
        let books = [book("mid", addedAt: 2), book("new", addedAt: 3), book("old", addedAt: 1)]
        XCTAssertEqual(books.sorted(by: .addedNewest).map(\.title), ["new", "mid", "old"])
        XCTAssertEqual(books.sorted(by: .addedOldest).map(\.title), ["old", "mid", "new"])
    }

    /// A book with no `addedAt` sorts as if added at epoch zero -- last under "newest", first
    /// under "oldest". Matches Kotlin's `?: 0.0`.
    func testMissingAddedAtSortsAsZero() {
        let books = [book("known", addedAt: 5), book("unknown")]
        XCTAssertEqual(books.sorted(by: .addedNewest).map(\.title), ["known", "unknown"])
        XCTAssertEqual(books.sorted(by: .addedOldest).map(\.title), ["unknown", "known"])
    }

    /// Shelf views sort by when a book joined *that shelf*, which is not when it joined the
    /// library.
    func testAddedAtAccessorCanBeOverridden() {
        let books = [book("a", addedAt: 1), book("b", addedAt: 2)]
        let shelfJoinedAt: [String: Double] = ["a": 100, "b": 50]
        XCTAssertEqual(
            books.sorted(by: .addedNewest, addedAt: { shelfJoinedAt[$0.title] }).map(\.title),
            ["a", "b"]
        )
    }

    /// Swift's `sort` is not stable; JavaScript's and Kotlin's both are. Without the index
    /// tiebreak in `sorted(by:)`, the volumes of one author would come out in a different order
    /// here than on the website for the same library.
    func testTiesKeepTheirOriginalOrder() {
        let books = [
            book("Volume 3", author: "Same Author"),
            book("Volume 1", author: "Same Author"),
            book("Volume 2", author: "Same Author"),
        ]
        XCTAssertEqual(
            books.sorted(by: .authorAsc).map(\.title),
            ["Volume 3", "Volume 1", "Volume 2"]
        )
        XCTAssertEqual(
            books.sorted(by: .authorDesc).map(\.title),
            ["Volume 3", "Volume 1", "Volume 2"],
            "reversing the comparison must not reverse equal elements"
        )
    }

    /// Deliberately *not* numeric collation. `localizedStandardCompare` would give the nicer
    /// ordering (Volume 2 before Volume 10) but the website sorts with a bare `localeCompare()`,
    /// so matching it means "Volume 10" comes first. Changing this means changing all three
    /// clients together.
    func testTitleSortIsNotNumericAware() {
        let books = [book("Volume 2"), book("Volume 10")]
        XCTAssertEqual(books.sorted(by: .titleAsc).map(\.title), ["Volume 10", "Volume 2"])
    }

    func testSortingARealLibraryIsOrderPreservingInSize() throws {
        let books = try Fixture.decode(BooksResponse.self, from: "books.json").books
        for mode in SortMode.allCases {
            XCTAssertEqual(books.sorted(by: mode).count, books.count, "\(mode)")
            XCTAssertEqual(
                Set(books.sorted(by: mode).map(\.url)),
                Set(books.map(\.url)),
                "\(mode) must reorder, not drop or duplicate"
            )
        }
    }
}
