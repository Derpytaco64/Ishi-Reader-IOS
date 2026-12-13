import XCTest
import SwiftUI
@testable import IshiReader

/// The reader's own states, which are the ones a user on a self-hosted server actually meets
/// first: a book being fetched, and a book that could not be.
///
/// The page itself is deliberately absent. Readium renders into a web view, and this harness
/// gives a view 50ms on a run loop with no network — a captured page would be a picture of an
/// empty web view, which is exactly the kind of plausible-looking rubbish the harness was
/// rewritten to refuse. Checking the typeset page needs a device, and that is listed as such in
/// PORT_PLAN's verification section.
@MainActor
final class ReaderScreenshots: XCTestCase {

    private func capture(
        _ model: ReaderViewModel,
        named name: String,
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            ReaderContent(model: model, onClose: {})
                .appSettings(AppSettings()),
            named: name,
            devices: devices
        )
    }

    /// The chrome over the loading state, which is how the reader opens: the title bar is visible
    /// on arrival here, unlike on Android, because iOS has no back button to fall back on.
    func testOpeningABook() throws {
        try capture(
            .preview(isLoading: true),
            named: "Reader-1-Opening",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// A long title has to truncate beside the close button rather than push it off the edge.
    func testALongTitleInTheChrome() throws {
        try capture(
            .preview(
                book: Book(
                    title: "A Title Long Enough That It Cannot Possibly Fit Across A Phone's "
                        + "Title Bar Beside A Close Button",
                    author: "Sample Author 23",
                    cover: "",
                    url: "/read/manifest/long"
                ),
                isLoading: true
            ),
            named: "Reader-2-LongTitle",
            devices: [.phone, .phoneSmall]
        )
    }

    func testABookThatCouldNotBeFetched() throws {
        try capture(
            .preview(errorMessage: "Couldn't reach the server."),
            named: "Reader-3-Unreachable",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// The longest message any of these paths produces, so the two buttons under it are checked
    /// against text that wraps.
    func testABookThatCouldNotBeRead() throws {
        try capture(
            .preview(
                errorMessage: "This book's downloaded file couldn't be read. "
                    + "Try downloading it again."
            ),
            named: "Reader-4-Unreadable",
            devices: [.phone, .phoneSmall]
        )
    }

    /// Chrome hidden, which is every state after the first tap. Nothing of the app should be left
    /// on screen -- a bar that fades out but keeps its background would be visible here.
    func testChromeHidden() throws {
        try capture(
            .preview(errorMessage: "Couldn't reach the server.", isChromeVisible: false),
            named: "Reader-5-ChromeHidden"
        )
    }
}
