import XCTest
import SwiftUI
@testable import IshiReader

/// The rings around the avatar, which are two arcs drawn into a `Canvas` and therefore invisible
/// to every other kind of check this project has.
///
/// What a picture is for here: whether a 28pt avatar still reads as a face with two rings around
/// it, whether the gap between segments is enough to tell two downloads apart at that size, and
/// whether the whole thing survives a dark background.
@MainActor
final class ActivityScreenshots: XCTestCase {

    private func progress(_ id: String, _ received: Int64, _ total: Int64?) -> DownloadProgress {
        DownloadProgress(manifestURL: id, receivedBytes: received, totalBytes: total)
    }

    private func capture(
        _ downloads: [DownloadProgress],
        isSyncing: Bool,
        named name: String
    ) throws {
        let settings = AppSettings()
        try ScreenshotHarness.capture(
            // Shown at the size it ships at and again much larger: at 28pt a ring is four pixels
            // of arc, which is the point of the picture, but a defect in how the arcs are laid
            // out is only legible blown up.
            HStack(spacing: 48) {
                ActivityRings(downloads: downloads, isSyncing: isSyncing) {
                    AvatarCircle(name: "Guest", url: nil, diameter: 28)
                }
                ActivityRings(downloads: downloads, isSyncing: isSyncing) {
                    AvatarCircle(name: "Guest", url: nil, diameter: 96)
                }
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(IshiTheme.background)
            .appSettings(settings),
            named: name,
            devices: [.phone]
        )
    }

    func testOneDownload() throws {
        try capture([progress("a", 40, 100)], isSyncing: false, named: "Activity-1-One-Download")
    }

    /// Two at once, weighted by size: the 900-byte book claims most of the ring even though it
    /// has barely started, which is the thing the weighting is for.
    func testTwoDownloadsAreWeightedBySize() throws {
        try capture(
            [progress("a", 90, 100), progress("b", 100, 900)],
            isSyncing: false,
            named: "Activity-2-Two-Downloads"
        )
    }

    /// A server that sent no `Content-Length`. There is no fraction to draw, so the arc is full
    /// and still rather than absent -- something *is* downloading.
    func testADownloadWithNoKnownSize() throws {
        try capture([progress("a", 4_096, nil)], isSyncing: false, named: "Activity-3-Unknown-Size")
    }

    /// Syncing with nothing downloading: the outer ring alone. Frozen at the start of its spin,
    /// since a static render cannot show rotation.
    func testSyncingOnly() throws {
        try capture([], isSyncing: true, named: "Activity-4-Syncing")
    }

    func testDownloadingAndSyncingAtOnce() throws {
        try capture(
            [progress("a", 40, 100), progress("b", 10, 100)],
            isSyncing: true,
            named: "Activity-5-Both"
        )
    }

    /// Idle, which is what the toolbar looks like almost all the time: no rings at all, and the
    /// avatar in the same place it would be without them.
    func testIdle() throws {
        try capture([], isSyncing: false, named: "Activity-6-Idle")
    }
}
