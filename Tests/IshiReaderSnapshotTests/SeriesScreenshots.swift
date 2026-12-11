import XCTest
import SwiftUI
@testable import IshiReader

/// The series overview is the one screen in the app with a bespoke piece of graphic design in it:
/// three covers fanned out behind each other with the series name across the centre one. Rotated,
/// offset, overlapping layout is exactly what no assertion can check and what the website's own
/// ratios were tuned by eye for, so these screenshots are the only review it gets.
@MainActor
final class SeriesScreenshots: XCTestCase {

    private func capture(
        _ model: SeriesViewModel,
        named name: String,
        coverSize: CoverSize = .medium,
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            NavigationStack {
                SeriesContent(model: model, coverSize: coverSize, onSelect: { _ in })
            },
            named: name,
            devices: devices
        )
    }

    private var books: [Book] { SeriesViewModel.previewBooks }

    /// The fan at every width. A card narrower than the fan's own 84pt covers plus their offsets
    /// is where the side covers would start clipping.
    func testOverviewGrid() throws {
        try capture(
            .preview(books: books),
            named: "Series-1-Overview",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// A one-volume series has no side covers at all, which has to look deliberate rather than
    /// like two failed image loads.
    func testAOneVolumeSeriesFan() throws {
        let solo = books.filter { $0.series?.name == "Sample Series 24" }
        try capture(.preview(books: solo), named: "Series-2-Single-Volume")
    }

    /// A two-volume series fans one cover to the left and nothing to the right, so the card is
    /// deliberately asymmetric.
    func testATwoVolumeSeriesFan() throws {
        let pair = books.filter { $0.series?.name == "Sample Series 16" }
        try capture(.preview(books: pair), named: "Series-3-Two-Volumes")
    }

    func testSquareAudiobookFans() throws {
        try capture(.preview(books: books, formatFilter: .audiobooks), named: "Series-4-Audiobook-Fans")
    }

    func testDrilledIntoASeries() throws {
        try capture(
            .preview(books: books, selectedSeriesKey: seriesKey(name: "Sample Series 6", isAudiobook: false)),
            named: "Series-5-Volumes",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// Inside an audiobook series every cover is square, so the grid drops the portrait slot and
    /// should pack noticeably tighter than the ebook series above.
    func testDrilledIntoAnAudiobookSeries() throws {
        try capture(
            .preview(books: books, selectedSeriesKey: seriesKey(name: "Sample Series 6", isAudiobook: true)),
            named: "Series-6-Audiobook-Volumes"
        )
    }

    func testReversedOrder() throws {
        try capture(
            .preview(
                books: books,
                selectedSeriesKey: seriesKey(name: "Sample Series 6", isAudiobook: false),
                sortDirection: .lastToFirst
            ),
            named: "Series-7-Last-To-First"
        )
    }

    func testNoSeriesInTheLibrary() throws {
        let standalone = [Book(title: "On Its Own", author: "Author", cover: "", url: "/read/manifest/x")]
        try capture(.preview(books: standalone), named: "Series-8-Empty")
    }

    func testOffline() throws {
        try capture(.preview(books: books, isStale: true), named: "Series-9-Offline")
    }

    func testUnreachableWithNothingCached() throws {
        try capture(
            .preview(
                books: [],
                errorMessage: "Couldn't reach the server, and there's no saved library on this device yet."
            ),
            named: "Series-10-Unreachable"
        )
    }
}
