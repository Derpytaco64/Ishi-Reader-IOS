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
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            NavigationStack {
                BookDetailContent(
                    model: .preview(book: book, percentRead: percentRead),
                    onRead: onRead,
                    onOpenSeries: onOpenSeries
                )
                .appSettings(settings)
            },
            named: name,
            devices: devices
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
