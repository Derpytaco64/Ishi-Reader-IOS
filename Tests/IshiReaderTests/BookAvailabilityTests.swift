import XCTest
@testable import IshiReader

/// What every grid asks before drawing a cover. Two small rules, both of which are wrong in an
/// obvious way if they are wrong at all -- a library where every book is dimmed, or one where the
/// switch hides nothing.
@MainActor
final class BookAvailabilityTests: XCTestCase {

    private func book(_ url: String) -> Book {
        Book(title: url, author: "", cover: "", url: url)
    }

    private var here: Book { book("/read/manifest/here") }
    private var elsewhere: Book { book("/read/manifest/elsewhere") }

    private func availability(
        downloaded: [Book] = [],
        isOffline: Bool = false,
        showDownloadedOnly: Bool = false
    ) -> BookAvailability {
        BookAvailability(
            downloaded: Set(downloaded.map(\.manifestURL)),
            isOffline: isOffline,
            showDownloadedOnly: showDownloadedOnly
        )
    }

    // MARK: - Dimming

    /// The rule in one test: dimmed means "cannot be opened right now", which takes both halves.
    func testOnlyAnUndownloadedBookOnAnUnreachableServerIsDimmed() {
        let offline = availability(downloaded: [here], isOffline: true)
        XCTAssertFalse(offline.isDimmed(here))
        XCTAssertTrue(offline.isDimmed(elsewhere))

        let online = availability(downloaded: [here], isOffline: false)
        XCTAssertFalse(online.isDimmed(here))
        XCTAssertFalse(
            online.isDimmed(elsewhere),
            "a book that simply has not been downloaded yet opens fine, and dimming it would make most of a healthy library look broken"
        )
    }

    // MARK: - The switch

    func testTheSwitchOffChangesNothing() {
        let availability = availability(downloaded: [here])
        XCTAssertEqual(availability.filtered([here, elsewhere]).map(\.id), [here.id, elsewhere.id])
    }

    func testTheSwitchOnKeepsOnlyWhatIsOnTheDevice() {
        let availability = availability(downloaded: [here], showDownloadedOnly: true)
        XCTAssertEqual(availability.filtered([here, elsewhere]).map(\.id), [here.id])
    }

    /// A series with one volume downloaded still appears; the volumes inside it then filter down
    /// to that one. Only a series with nothing on the device disappears.
    func testASeriesSurvivesIfAnyVolumeIsDownloaded() {
        let availability = availability(downloaded: [here], showDownloadedOnly: true)
        XCTAssertTrue(availability.keepsAny([here, elsewhere]))
        XCTAssertFalse(availability.keepsAny([elsewhere]))
    }

    func testWithTheSwitchOffEverySeriesIsKept() {
        let availability = availability(downloaded: [])
        XCTAssertTrue(availability.keepsAny([elsewhere]))
    }

    // MARK: - Where the switch is stored

    /// Per device, not per account: it follows which books are on *this* phone, and a value
    /// synced from an iPad would hide books that are sitting right here.
    func testTheSwitchIsRememberedOnThisDeviceOnly() throws {
        let suite = "BookAvailabilityTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)

        let availability = BookAvailability(downloads: nil, preferences: preferences)
        XCTAssertFalse(availability.showDownloadedOnly)

        availability.showDownloadedOnly = true
        XCTAssertTrue(preferences.showDownloadedOnly)

        let reopened = BookAvailability(downloads: nil, preferences: preferences)
        XCTAssertTrue(reopened.showDownloadedOnly, "the switch should survive a relaunch")
    }
}
