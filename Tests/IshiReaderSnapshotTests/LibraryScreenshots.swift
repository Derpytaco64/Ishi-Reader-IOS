import XCTest
import SwiftUI
@testable import IshiReader

/// The library grid and the cover card, in every state worth looking at.
///
/// This is the densest layout in the app and the one most likely to go wrong invisibly: covers
/// that fail to load, a square audiobook cover letterboxed into a portrait row, a two-line title
/// pushing its neighbours out of line, a progress border clipped at the corners. None of that
/// fails a test -- it just looks wrong, and with no Simulator the uploaded artifact is the only
/// place to see it.
///
/// Note the covers are all placeholders: the fixtures are scrubbed and carry no image data, and
/// `AsyncImage` would not fetch during a synchronous render anyway. That makes these screenshots
/// a fair picture of the *offline* grid, which is a state the app will be in often.
@MainActor
final class LibraryScreenshots: XCTestCase {

    private func capture(
        _ model: LibraryViewModel,
        named name: String,
        coverSize: CoverSize = .medium,
        availability: BookAvailability = BookAvailability(downloaded: []),
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            NavigationStack {
                LibraryContent(model: model, coverSize: coverSize, onSelect: { _ in })
                    .bookAvailability(availability)
            },
            named: name,
            devices: devices
        )
    }

    private var books: [Book] { LibraryViewModel.previewBooks }

    func testBooksTab() throws {
        try capture(
            .preview(books: books),
            named: "Library-1-Books",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// Square covers with the portrait slot dropped -- the rows should pack tighter here than on
    /// the Books tab.
    func testAudiobooksTab() throws {
        try capture(.preview(books: books, tab: .audiobooks), named: "Library-2-Audiobooks")
    }

    func testMangaTab() throws {
        try capture(.preview(books: books, tab: .manga), named: "Library-3-Manga")
    }

    /// Search hides the tab strip, because results span the whole library and a tab strip beside
    /// them would imply a filter that is not applied.
    func testSearchResults() throws {
        try capture(
            .preview(books: books, searchQuery: "Sample"),
            named: "Library-4-Search",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    func testSearchWithNoResults() throws {
        try capture(.preview(books: books, searchQuery: "zzzz"), named: "Library-5-Search-Empty")
    }

    func testOfflineLibrary() throws {
        try capture(.preview(books: books, isStale: true), named: "Library-6-Offline")
    }

    func testEmptyLibrary() throws {
        try capture(.preview(books: []), named: "Library-7-Empty")
    }

    func testUnreachableWithNothingCached() throws {
        try capture(
            .preview(
                books: [],
                errorMessage: "Couldn't reach the server, and there's no saved library on this device yet."
            ),
            named: "Library-8-Unreachable"
        )
    }

    /// The three cover sizes are a stored preference, so all three need checking -- "small" on an
    /// iPad and "large" on an iPhone SE are the extremes where an adaptive grid misbehaves.
    func testSmallCovers() throws {
        try capture(
            .preview(books: books),
            named: "Library-9-Covers-Small",
            coverSize: .small,
            devices: [.phoneSmall, .pad]
        )
    }

    func testLargeCovers() throws {
        try capture(
            .preview(books: books),
            named: "Library-10-Covers-Large",
            coverSize: .large,
            devices: [.phoneSmall, .pad]
        )
    }

    // MARK: - Offline and the downloaded-only switch

    /// Offline with two books downloaded: those two are openable and the rest are not, which is
    /// what the dimming says. The grid is deliberately *not* filtered here -- a book that cannot
    /// be opened right now is still a book the reader owns, and hiding it would make the library
    /// look like it had shrunk.
    func testOfflineDimsWhatCannotBeOpened() throws {
        let downloaded = Set(books.prefix(2).map(\.manifestURL))
        try capture(
            .preview(books: books, isStale: true),
            named: "Library-11-Offline-Dimmed",
            availability: BookAvailability(downloaded: downloaded, isOffline: true),
            devices: [.phone, .phoneSmall]
        )
    }

    /// And with the switch on, where hiding them is exactly what was asked for.
    func testTheDownloadedOnlySwitchHidesTheRest() throws {
        let downloaded = Set(books.prefix(2).map(\.manifestURL))
        try capture(
            .preview(books: books),
            named: "Library-12-Downloaded-Only",
            availability: BookAvailability(
                downloaded: downloaded,
                isOffline: false,
                showDownloadedOnly: true
            )
        )
    }
}

/// The cover card on its own, large enough to actually inspect.
///
/// Separate from the grid because the details that matter here -- where the progress border starts
/// and ends, whether a square cover centres in a portrait slot, whether two title lines are always
/// reserved -- are invisible at grid scale.
@MainActor
final class BookCoverCardScreenshots: XCTestCase {

    private func card(
        _ book: Book,
        progress: Double? = nil,
        dimmed: Bool = false,
        selected: Bool = false,
        uniform: Bool = true
    ) -> some View {
        BookCoverCard(
            book: book,
            coverURL: nil,
            progressPercent: progress,
            isDimmed: dimmed,
            isSelected: selected,
            uniformCoverSlot: uniform
        )
        .frame(width: 180)
        .padding(24)
        .background(IshiTheme.background)
    }

    private var epub: Book {
        Book(
            title: "A Title Long Enough To Need Two Lines",
            author: "Sample Author 23",
            cover: "",
            url: "a"
        )
    }

    private var audiobook: Book {
        Book(title: "An Audiobook", author: "Sample Author 18", cover: "", url: "b", isAudiobook: true)
    }

    /// The whole point of the perimeter treatment: progress has to be legible at a glance and
    /// unclipped at the corners. 0 and 100 are the ends where a stroke-inset mistake shows.
    func testProgressBorderAtEveryQuarter() throws {
        for percent in [0.0, 25.0, 50.0, 75.0, 100.0] {
            try ScreenshotHarness.capture(
                card(epub, progress: percent),
                named: "CoverCard-Progress-\(Int(percent))"
            )
        }
    }

    func testNoProgressDrawsNoBorderAtAll() throws {
        try ScreenshotHarness.capture(card(epub), named: "CoverCard-NoProgress")
    }

    /// A square cover in a portrait slot: the border must trace the *cover*, not the empty slot
    /// around it. Getting this wrong is what the Android version had to fix.
    func testSquareCoverInAPortraitSlot() throws {
        try ScreenshotHarness.capture(
            card(audiobook, progress: 60, uniform: true),
            named: "CoverCard-Square-In-Portrait-Slot"
        )
    }

    func testSquareCoverInItsOwnSlot() throws {
        try ScreenshotHarness.capture(
            card(audiobook, progress: 60, uniform: false),
            named: "CoverCard-Square-Own-Slot"
        )
    }

    /// Dimmed means "cannot be opened right now", which has to be obvious without being mistaken
    /// for a loading state.
    func testDimmedWhenUnavailableOffline() throws {
        try ScreenshotHarness.capture(card(epub, dimmed: true), named: "CoverCard-Dimmed")
    }

    func testSelected() throws {
        try ScreenshotHarness.capture(
            card(epub, progress: 30, selected: true),
            named: "CoverCard-Selected"
        )
    }
}
