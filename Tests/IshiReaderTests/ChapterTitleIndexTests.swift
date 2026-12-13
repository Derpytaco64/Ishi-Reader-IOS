import XCTest
import ReadiumShared
@testable import IshiReader

/// "Which chapter am I in?" -- a rule with more corners than it looks, and the only part of the
/// reader that is pure enough to pin completely without a device.
final class ChapterTitleIndexTests: XCTestCase {

    private func link(_ href: String, _ title: String? = nil, children: [Link] = []) -> Link {
        Link(href: href, mediaType: .xhtml, title: title, children: children)
    }

    private func locator(_ href: String) -> Locator {
        Locator(href: AnyURL(string: href)!, mediaType: .xhtml)
    }

    private let readingOrder = [
        "c1.xhtml", "c2.xhtml", "c3.xhtml", "c4.xhtml", "c5.xhtml",
    ]

    private func index(_ toc: [Link]) -> ChapterTitleIndex {
        ChapterTitleIndex(
            readingOrder: readingOrder.map { link($0) },
            tableOfContents: TOCEntry.flatten(toc)
        )
    }

    // MARK: - The rule

    /// A resource with no entry of its own belongs to the last chapter that started before it.
    /// That is the whole rule, and it is what makes a three-entry TOC describe a twenty-resource
    /// book.
    func testAResourceBetweenTwoEntriesBelongsToTheEarlierOne() {
        let chapters = index([link("c1.xhtml", "One"), link("c4.xhtml", "Two")])

        XCTAssertEqual(chapters.title(for: locator("c1.xhtml")), "One")
        XCTAssertEqual(chapters.title(for: locator("c2.xhtml")), "One")
        XCTAssertEqual(chapters.title(for: locator("c3.xhtml")), "One")
        XCTAssertEqual(chapters.title(for: locator("c4.xhtml")), "Two")
        XCTAssertEqual(chapters.title(for: locator("c5.xhtml")), "Two")
    }

    /// Nothing precedes the first entry, so a resource before it has no chapter rather than
    /// borrowing the one after.
    func testAResourceBeforeTheFirstEntryHasNoChapter() {
        let chapters = index([link("c3.xhtml", "Three")])

        XCTAssertNil(chapters.title(for: locator("c1.xhtml")))
        XCTAssertEqual(chapters.title(for: locator("c3.xhtml")), "Three")
    }

    /// Sub-sections count. A reader inside "1.2" is in "1.2", not in the parent chapter -- which
    /// is why the TOC is flattened before the rule is applied rather than only its top level
    /// being considered.
    func testANestedEntryWinsOverItsParent() {
        let chapters = index([
            link("c1.xhtml", "Part One", children: [
                link("c2.xhtml", "Chapter Two"),
                link("c4.xhtml", "Chapter Four"),
            ]),
        ])

        XCTAssertEqual(chapters.title(for: locator("c1.xhtml")), "Part One")
        XCTAssertEqual(chapters.title(for: locator("c2.xhtml")), "Chapter Two")
        XCTAssertEqual(chapters.title(for: locator("c3.xhtml")), "Chapter Two")
        XCTAssertEqual(chapters.title(for: locator("c4.xhtml")), "Chapter Four")
    }

    /// The running best may only move forward, so a TOC listed out of reading order resolves
    /// differently depending on which resource is asked about. This is the behaviour the index
    /// replays per resource rather than collapsing into one sweep -- collapsing it would answer
    /// "Late" for `c2` here, and the two answers are not interchangeable.
    func testATableOfContentsOutOfReadingOrderIsReplayedPerResource() {
        let chapters = index([link("c4.xhtml", "Late"), link("c2.xhtml", "Early")])

        XCTAssertEqual(chapters.title(for: locator("c2.xhtml")), "Early")
        XCTAssertEqual(chapters.title(for: locator("c4.xhtml")), "Late")
    }

    // MARK: - Things a real EPUB does

    /// A TOC entry points at a heading *inside* a chapter far more often than at the chapter
    /// file, and the reading order has no fragment at all. Without the fragment-stripped retry
    /// the whole book would have no chapter title.
    func testAFragmentInTheLocatorStillFindsTheResource() {
        let chapters = index([link("c2.xhtml", "Two")])

        XCTAssertEqual(chapters.title(for: locator("c2.xhtml#section-3")), "Two")
    }

    /// Covers, copyright pages and landmark entries routinely point outside the spine.
    func testAnEntryPointingOutsideTheReadingOrderIsIgnored() {
        let chapters = index([link("cover.jpg", "Cover"), link("c2.xhtml", "Two")])

        XCTAssertNil(chapters.title(for: locator("c1.xhtml")))
        XCTAssertEqual(chapters.title(for: locator("c2.xhtml")), "Two")
    }

    func testALocatorOutsideTheReadingOrderHasNoChapter() {
        let chapters = index([link("c1.xhtml", "One")])

        XCTAssertNil(chapters.title(for: locator("somewhere-else.xhtml")))
    }

    /// An empty TOC is the ordinary case for an EPUB with no nav document, and must not be
    /// mistaken for "every page is chapter one".
    func testNoTableOfContentsMeansNoChapterTitles() {
        let chapters = index([])

        XCTAssertNil(chapters.title(for: locator("c1.xhtml")))
    }

    // MARK: - Flattening

    func testFlatteningKeepsDocumentOrderAndRecordsDepth() {
        let entries = TOCEntry.flatten([
            link("c1.xhtml", "One", children: [
                link("c2.xhtml", "One A", children: [link("c3.xhtml", "One A i")]),
            ]),
            link("c4.xhtml", "Two"),
        ])

        XCTAssertEqual(entries.map(\.title), ["One", "One A", "One A i", "Two"])
        XCTAssertEqual(entries.map(\.depth), [0, 1, 2, 0])
        XCTAssertEqual(entries.map(\.id), [0, 1, 2, 3])
    }

    /// A titleless wrapper is not a destination, but its children are -- and they keep the depth
    /// they would have had, so dropping the wrapper does not take a chapter's sub-sections with
    /// it or shunt them a level right.
    func testATitlelessEntryIsDroppedButItsChildrenAreKept() {
        let entries = TOCEntry.flatten([
            link("c1.xhtml", children: [link("c2.xhtml", "Kept")]),
            link("c3.xhtml", "   ", children: [link("c4.xhtml", "Also kept")]),
        ])

        XCTAssertEqual(entries.map(\.title), ["Kept", "Also kept"])
        XCTAssertEqual(entries.map(\.depth), [0, 0])
    }

    func testTheReadingOrderFallbackNumbersWhatItCannotName() {
        let entries = TOCEntry.fromReadingOrder([
            link("c1.xhtml", "Named"),
            link("c2.xhtml"),
        ])

        XCTAssertEqual(entries.map(\.title), ["Named", "Section 2"])
        XCTAssertEqual(entries.map(\.depth), [0, 0])
    }
}
