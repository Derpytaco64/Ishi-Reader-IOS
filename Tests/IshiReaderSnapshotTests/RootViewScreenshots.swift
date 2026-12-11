import XCTest
import SwiftUI
@testable import IshiReader

/// The signed-in scaffold, which is as far as the app gets until the tab shell lands.
///
/// `SignedInContent` is rendered directly rather than through `SignedInScaffold`, because
/// `ImageRenderer` does not run `.task` -- a view that loads its own data could only ever be
/// captured mid-spinner. Capturing the states that matter instead means the failure and offline
/// cases get looked at too, and those are the ones most likely to be left looking broken.
@MainActor
final class RootViewScreenshots: XCTestCase {

    private func book(_ title: String, _ author: String) -> Book {
        Book(
            title: title,
            author: author,
            cover: "/api/covers/\(title.hashValue).jpg",
            url: "/read/manifest/\(title)"
        )
    }

    private var sampleBooks: [Book] {
        [
            book("Sample Book 814", "Sample Author 23"),
            book("Sample Book 173", "Sample Author 18"),
            book("Sample Book 212", "Sample Author 26"),
            book("A Title Long Enough To Need Wrapping On A Small Phone", "Sample Author 4"),
        ]
    }

    func testSignedInLibrary() throws {
        try ScreenshotHarness.capture(
            SignedInContent(
                state: .loaded(books: sampleBooks, isStale: false),
                title: "Guest",
                onRetry: {},
                onSignOut: {}
            ),
            named: "SignedIn-1-Library",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// The state a user actually sees on a train: a cached library, with undownloaded books that
    /// cannot be opened.
    func testSignedInOffline() throws {
        try ScreenshotHarness.capture(
            SignedInContent(
                state: .loaded(books: sampleBooks, isStale: true),
                title: "Guest",
                onRetry: {},
                onSignOut: {}
            ),
            named: "SignedIn-2-Offline"
        )
    }

    /// A first launch with no connectivity and nothing cached -- the one case where an
    /// unreachable server is a hard failure.
    func testSignedInWithNoLibraryAvailable() throws {
        try ScreenshotHarness.capture(
            SignedInContent(
                state: .failed(
                    "Couldn't reach the server, and there's no saved library on this device yet."
                ),
                title: "Library",
                onRetry: {},
                onSignOut: {}
            ),
            named: "SignedIn-3-Unreachable",
            devices: [.phone, .phoneSmall]
        )
    }

    func testSignedInEmptyLibrary() throws {
        try ScreenshotHarness.capture(
            SignedInContent(
                state: .loaded(books: [], isStale: false),
                title: "Guest",
                onRetry: {},
                onSignOut: {}
            ),
            named: "SignedIn-4-Empty"
        )
    }
}
