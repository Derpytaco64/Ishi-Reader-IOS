import XCTest
import SwiftUI
@testable import IshiReader

/// Home, which is four shelves of different shapes stacked in a user-reorderable order -- the
/// screen most likely to look wrong in a way no assertion would catch. Specifically: a carousel
/// whose cards do not share a baseline with the grid below it, a Remove button that sits at a
/// different height on the one card with no progress bar, and a reordered or part-hidden shelf
/// list leaving a gap where a heading used to be.
@MainActor
final class HomeScreenshots: XCTestCase {

    private func capture(
        _ model: HomeViewModel,
        named name: String,
        settings: AppSettings = AppSettings(),
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            NavigationStack {
                HomeContent(model: model, settings: settings, onSelect: { _ in })
            },
            named: name,
            devices: devices
        )
    }

    func testAllFourShelves() throws {
        try capture(
            .previewPopulated(),
            named: "Home-1-All-Shelves",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// The card with no percent yet is the one that matters here: its Remove button has to line up
    /// with its neighbours', which is why the bar's height is reserved rather than conditional.
    func testContinueReadingOnly() throws {
        let books = LibraryViewModel.previewBooks
        try capture(
            .preview(continueReading: [
                ContinueReadingItem(book: books[0], percent: 3),
                ContinueReadingItem(book: books[1], percent: nil),
                ContinueReadingItem(book: books[2], percent: 64),
                ContinueReadingItem(book: books[4], percent: 99.9),
            ]),
            named: "Home-2-Continue-Reading",
            devices: [.phone, .phoneSmall]
        )
    }

    /// A reordered, partly hidden shelf list -- the stored preference this screen reads, and the
    /// case where a stray heading or empty gap would show.
    func testReorderedAndHiddenShelves() throws {
        var settings = AppSettings()
        settings.shelfOrder = [.myLibrary, .recentlyAdded, .continueReading, .lastSeriesRead]
        settings.shelfVisibility = [.continueReading: false, .lastSeriesRead: false]
        try capture(.previewPopulated(), named: "Home-3-Reordered", settings: settings)
    }

    /// Cover size drives both the carousel card width and the grid's column count, so the two
    /// extremes are where the shelves stop agreeing with each other.
    func testSmallCovers() throws {
        var settings = AppSettings()
        settings.coverSize = .small
        try capture(
            .previewPopulated(),
            named: "Home-4-Covers-Small",
            settings: settings,
            devices: [.phoneSmall, .pad]
        )
    }

    func testLargeCovers() throws {
        var settings = AppSettings()
        settings.coverSize = .large
        try capture(
            .previewPopulated(),
            named: "Home-5-Covers-Large",
            settings: settings,
            devices: [.phoneSmall, .pad]
        )
    }

    func testOffline() throws {
        let books = LibraryViewModel.previewBooks
        try capture(
            .preview(recentlyAdded: books, myLibrary: books, isStale: true),
            named: "Home-6-Offline"
        )
    }

    func testEmptyLibrary() throws {
        try capture(.preview(), named: "Home-7-Empty")
    }

    func testUnreachableWithNothingCached() throws {
        try capture(
            .preview(errorMessage: "Couldn't reach the server, and there's no saved library on this device yet."),
            named: "Home-8-Unreachable"
        )
    }

    /// A custom accent has to reach the Continue Reading bar, which is the one place on this
    /// screen that paints with it directly rather than through the tint.
    func testACustomAccentReachesTheProgressBar() throws {
        var settings = AppSettings()
        settings.accentColor = "#4C7DF0"
        let books = LibraryViewModel.previewBooks
        try capture(
            .preview(continueReading: [ContinueReadingItem(book: books[0], percent: 55)]),
            named: "Home-9-Custom-Accent",
            settings: settings
        )
    }
}
