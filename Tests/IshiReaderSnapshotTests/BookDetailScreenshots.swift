import XCTest
import SwiftUI
@testable import IshiReader

/// The book detail screen, whose layout risk is all in the header: a 120pt cover beside a column
/// that has to hold a two-line title, a subtitle, an author, a series link, a format label and a
/// progress dial without any of them colliding or pushing the dial off the edge on a small phone.
/// The chip rows below it are a custom wrapping layout, so they get checked here too.
@MainActor
final class BookDetailScreenshots: XCTestCase {

    private func capture(
        _ book: Book,
        named name: String,
        percentRead: Double? = nil,
        settings: AppSettings = AppSettings(),
        onRead: ((Book) -> Void)? = { _ in },
        onOpenSeries: ((Book) -> Void)? = { _ in },
        devices: [ScreenshotHarness.Device] = [.phone],
        highlights: [StoredHighlight] = [],
        bookmarks: [StoredBookmark] = [],
        notes: [StoredNote] = []
    ) throws {
        try ScreenshotHarness.capture(
            NavigationStack {
                BookDetailContent(
                    model: .preview(
                        book: book,
                        percentRead: percentRead,
                        highlights: highlights,
                        bookmarks: bookmarks,
                        notes: notes
                    ),
                    onRead: onRead,
                    onOpenSeries: onOpenSeries
                )
                .appSettings(settings)
            },
            named: name,
            devices: devices
        )
    }

    /// The annotations section, which only appears for a book that has some. Its rows are the
    /// reader panel's, but with explicit edit and delete buttons rather than swipe actions -- a
    /// list inside this screen's scroll view would need a fixed height and bring its own scroll
    /// bar with it -- so this is the picture that checks a row still reads as one line of
    /// information with two buttons beside it rather than three competing things.
    func testTheAnnotationsSection() throws {
        try capture(
            // A sparse book on purpose. The section sits under the description, and with the
            // fully-populated fixture it lands below the fold -- the first capture of this case
            // showed the header and nothing of what it was for. The harness renders one screen,
            // not a scrolled page, so the fixture has to leave room.
            Book(
                title: "A Marked-Up Book",
                author: "Sample Author 23",
                cover: "",
                url: "/read/manifest/annotated"
            ),
            named: "BookDetail-11-Annotations",
            percentRead: 42.5,
            devices: [.phone, .phoneSmall],
            highlights: DetailFixtures.highlights,
            bookmarks: DetailFixtures.bookmarks,
            notes: DetailFixtures.notes
        )
    }

    /// Everything populated at once, on every screen size -- the small phone is where the header
    /// column runs out of width.
    func testEverythingPopulated() throws {
        try capture(
            BookDetailViewModel.previewBook,
            named: "BookDetail-1-Full",
            percentRead: 42.5,
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// A square cover, an "Audiobook" label, an exact time remaining instead of an estimate, and
    /// a Play button that is deliberately dead: the player is Phase 6, and the shell passes nil
    /// for an audiobook's action, which is how the app itself now looks.
    func testAudiobook() throws {
        try capture(
            BookDetailViewModel.previewAudiobook,
            named: "BookDetail-2-Audiobook",
            percentRead: 31.4,
            onRead: nil,
            devices: [.phone, .phoneSmall]
        )
    }

    /// Nothing but a title and an author, which is what a bare EPUB with no metadata produces.
    /// The gap where the chips, genres and description would be has to close up cleanly.
    func testMinimalMetadata() throws {
        try capture(
            Book(title: "Untitled Document", author: "", cover: "", url: "/read/manifest/bare"),
            named: "BookDetail-3-Minimal",
            onOpenSeries: nil
        )
    }

    /// No position yet: the dial is absent rather than drawn at zero.
    func testNoProgressYet() throws {
        try capture(BookDetailViewModel.previewBook, named: "BookDetail-4-Unread")
    }

    func testFinished() throws {
        try capture(BookDetailViewModel.previewBook, named: "BookDetail-5-Finished", percentRead: 100)
    }

    /// Barely started, which is where a progress ring with a round line cap can render as a dot
    /// in the wrong place or as nothing at all.
    func testBarelyStarted() throws {
        try capture(BookDetailViewModel.previewBook, named: "BookDetail-6-Just-Started", percentRead: 0.4)
    }

    /// A custom accent has to reach the dial, the Play button, the format label and the series
    /// link, and the button's own label has to stay readable against it -- that last one is picked
    /// by luminance, so a light accent must flip it to black.
    func testACustomAccentReachesEveryAccentedElement() throws {
        var settings = AppSettings()
        settings.accentColor = "#4C7DF0"
        try capture(
            BookDetailViewModel.previewAudiobook,
            named: "BookDetail-7-Dark-Accent",
            percentRead: 55,
            settings: settings
        )

        var light = AppSettings()
        light.accentColor = "#E8F0A0"
        try capture(
            BookDetailViewModel.previewAudiobook,
            named: "BookDetail-8-Light-Accent",
            percentRead: 55,
            settings: light
        )
    }

    /// The disabled action with its explanation, which an EPUB no longer reaches now that 3c
    /// wired the Read button -- kept because `BookDetailScreen` still takes a nil action and this
    /// is the layout it produces: a dead control that says why, rather than one that looks live.
    func testTheActionWhenThereIsNothingToOpenItWith() throws {
        try capture(
            BookDetailViewModel.previewBook,
            named: "BookDetail-10-No-Reader",
            percentRead: 42.5,
            onRead: nil
        )
    }

    /// Many genres, which is the case the wrapping chip layout exists for -- these have to flow
    /// onto as many lines as they need with no clipping and no single overflowing row.
    func testManyGenresWrap() throws {
        let tagged = Book(
            title: "Tagged Heavily",
            author: "Sample Author 4",
            cover: "",
            url: "/read/manifest/tags",
            tags: [
                "fiction", "science fiction", "fantasy", "translated", "classics", "award winner",
                "short stories", "literary", "coming of age", "dystopian",
            ]
        )
        try capture(tagged, named: "BookDetail-9-Many-Genres", devices: [.phoneSmall, .pad])
    }
}

/// Enough of each kind to show the section's own layout, with the quotes long enough to wrap --
/// which is what a real highlight looks like.
private enum DetailFixtures {

    /// Each annotation gets its **own** place in the book. One shared locator made all three rows
    /// read "14.0%" while their chapter titles said chapters two, three and five -- a fixture
    /// disagreeing with itself, and one that left the book-order sort nothing to sort by, so the
    /// order on screen was the id tiebreak rather than the thing the section is supposed to show.
    static func locator(
        chapter: Int,
        position: Int,
        progression: Double,
        quote: String? = nil
    ) -> IshiReader.JSONValue {
        var object: [String: IshiReader.JSONValue] = [
            "href": .string("OEBPS/chapter-\(chapter).xhtml"),
            "type": .string("application/xhtml+xml"),
            "locations": .object([
                "position": .int(position),
                "totalProgression": .double(progression),
            ]),
        ]
        if let quote { object["text"] = .object(["highlight": .string(quote)]) }
        return .object(object)
    }

    static let highlights: [StoredHighlight] = [
        StoredHighlight(
            id: "h1",
            locator: locator(
                chapter: 2,
                position: 58,
                progression: 0.14,
                quote: "She had the particular stillness of someone who has decided something and not yet said it."
            ),
            color: "green",
            createdAt: 1_764_300_000_000,
            chapterTitle: "2. A Complication"
        ),
    ]

    static let bookmarks: [StoredBookmark] = [
        StoredBookmark(
            id: "b1",
            locator: locator(chapter: 3, position: 121, progression: 0.29),
            createdAt: 1_765_000_000_000,
            chapterTitle: "3. An Aside"
        ),
    ]

    static let notes: [StoredNote] = [
        StoredNote(
            id: "n1",
            locator: locator(
                chapter: 5,
                position: 236,
                progression: 0.57,
                quote: "the second letter, which he never sent"
            ),
            text: "This contradicts chapter two -- unless the letter is the one she burned.",
            createdAt: 1_765_100_000_000,
            updatedAt: 1_765_210_000_000,
            chapterTitle: "5. Correspondence"
        ),
    ]
}
