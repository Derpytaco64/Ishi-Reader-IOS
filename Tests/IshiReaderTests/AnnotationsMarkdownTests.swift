import XCTest
@testable import IshiReader

/// The export document, which is the one artefact a reader might put side by side with the one
/// the website or Android produced for the same book.
final class AnnotationsMarkdownTests: XCTestCase {

    private func highlight(_ id: String, at createdAt: Double, color: String = "yellow") -> StoredHighlight {
        StoredHighlight(
            id: id,
            locator: .object(["text": .object(["highlight": .string("a highlighted passage")])]),
            color: color,
            createdAt: createdAt,
            chapterTitle: "Chapter One"
        )
    }

    private func note(_ id: String, at createdAt: Double, text: String = "a thought") -> StoredNote {
        StoredNote(
            id: id,
            locator: .object(["text": .object(["highlight": .string("the passage")])]),
            text: text,
            createdAt: createdAt,
            chapterTitle: "Chapter Two"
        )
    }

    private func bookmark(_ id: String, at createdAt: Double) -> StoredBookmark {
        StoredBookmark(id: id, createdAt: createdAt, chapterTitle: "Chapter Three")
    }

    // MARK: - Shape

    func testTheHeaderCarriesTheTitleAndAuthor() {
        let document = AnnotationsMarkdown.document(
            title: "A Book",
            author: "An Author",
            notes: [note("n", at: 1)]
        )
        XCTAssertTrue(document.hasPrefix("# A Book\n*by An Author*\n"))
    }

    func testAnAuthorlessBookHasNoBylineLine() {
        for author in [nil, "", "   "] {
            let document = AnnotationsMarkdown.document(
                title: "A Book",
                author: author,
                notes: [note("n", at: 1)]
            )
            XCTAssertFalse(document.contains("*by"), "author: \(String(describing: author))")
        }
    }

    func testABookWithNothingInItSaysSo() {
        let document = AnnotationsMarkdown.document(title: "A Book", author: nil, notes: [])
        XCTAssertEqual(document, "# A Book\n\n_No annotations yet._\n")
    }

    /// Oldest first, across all three kinds at once -- the opposite of the panel's book order, and
    /// the point of the document: it is a record of writing them.
    func testEntriesComeOutOldestFirstRegardlessOfKind() {
        let document = AnnotationsMarkdown.document(
            title: "A Book",
            author: nil,
            notes: [note("n", at: 3_000)],
            highlights: [highlight("h", at: 1_000)],
            bookmarks: [bookmark("b", at: 2_000)]
        )

        let headings = document
            .split(separator: "\n")
            .filter { $0.hasPrefix("## ") }
            .map(String.init)

        XCTAssertEqual(headings.count, 3)
        XCTAssertTrue(headings[0].hasPrefix("## Highlight 1"), headings[0])
        XCTAssertTrue(headings[1].hasPrefix("## Bookmark 1"), headings[1])
        XCTAssertTrue(headings[2].hasPrefix("## Note 1"), headings[2])
    }

    /// Numbered per kind, not across the document: "Highlight 1, Highlight 2, Note 1".
    func testEachKindIsNumberedSeparately() {
        let document = AnnotationsMarkdown.document(
            title: "A Book",
            author: nil,
            notes: [note("n1", at: 2_000), note("n2", at: 4_000)],
            highlights: [highlight("h1", at: 1_000), highlight("h2", at: 3_000)]
        )

        for expected in ["## Highlight 1", "## Highlight 2", "## Note 1", "## Note 2"] {
            XCTAssertTrue(document.contains(expected), "missing \(expected)")
        }
    }

    func testAHighlightNamesItsColour() {
        let document = AnnotationsMarkdown.document(
            title: "A Book",
            author: nil,
            notes: [],
            highlights: [highlight("h", at: 1_000, color: "purple")]
        )
        XCTAssertTrue(document.contains("## Highlight 1 (purple)"), document)
    }

    func testAnEntryCarriesItsChapterQuoteAndBody() {
        let document = AnnotationsMarkdown.document(
            title: "A Book",
            author: nil,
            notes: [note("n", at: 1_000, text: "what I made of it")]
        )

        XCTAssertTrue(document.contains("*Chapter Two*"))
        XCTAssertTrue(document.contains("> the passage"))
        XCTAssertTrue(document.contains("what I made of it"))
    }

    /// A note's text is Markdown and goes in as written. This is the only place in the app where
    /// that convention means anything, so escaping it here would make it mean nothing anywhere.
    func testANotesOwnMarkdownIsNotEscaped() {
        let document = AnnotationsMarkdown.document(
            title: "A Book",
            author: nil,
            notes: [note("n", at: 1_000, text: "**emphatically** not `escaped`")]
        )
        XCTAssertTrue(document.contains("**emphatically** not `escaped`"), document)
    }

    func testSectionsAreSeparatedByARule() {
        let document = AnnotationsMarkdown.document(
            title: "A Book",
            author: nil,
            notes: [note("a", at: 1_000), note("b", at: 2_000)]
        )
        XCTAssertTrue(document.contains("\n\n---\n\n"))
    }

    // MARK: - Filenames

    func testTheFilenameKeepsTheTitleReadable() {
        XCTAssertEqual(
            AnnotationsMarkdown.filename(for: "A Perfectly Ordinary Title"),
            "A Perfectly Ordinary Title - Annotations.md"
        )
    }

    func testPathCharactersAreReplacedRatherThanStripped() {
        XCTAssertEqual(
            AnnotationsMarkdown.filename(for: "Either/Or: A Fragment"),
            "Either-Or- A Fragment - Annotations.md"
        )
    }

    func testRunsOfWhitespaceCollapse() {
        XCTAssertEqual(
            AnnotationsMarkdown.filename(for: "  Spaced   Out  "),
            "Spaced Out - Annotations.md"
        )
    }

    func testATitleOfNothingStillNamesAFile() {
        XCTAssertEqual(AnnotationsMarkdown.filename(for: "   "), "Untitled - Annotations.md")
    }

    /// A title of nothing but path characters becomes a dash rather than "Untitled", because the
    /// replacement happens before the emptiness check. Android's does exactly the same, and a book
    /// titled "///" is not the case worth diverging over.
    func testATitleOfOnlyPathCharactersBecomesADash() {
        XCTAssertEqual(AnnotationsMarkdown.filename(for: "///"), "- - Annotations.md")
    }
}
