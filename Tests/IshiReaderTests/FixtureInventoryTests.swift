import XCTest
@testable import IshiReader

/// Guards the fixture suite itself.
///
/// Two defects have already shipped on this project with CI fully green -- blank screenshots and
/// a blank app icon -- both because an output nobody asserted on turned out to be empty. The
/// decode suite has the same failure mode twice over: resolve the fixture directory wrongly and
/// every lookup fails in a way that is easy to miss in a log, or add a capture and simply forget
/// to decode it. Neither would turn the suite red on its own.
///
/// So the inventory is written down here and compared against the directory. A new capture fails
/// this test until it is either decoded by `ModelDecodingTests` or listed as deliberately not.
final class FixtureInventoryTests: XCTestCase {

    /// Captures `ModelDecodingTests` decodes through a real model.
    private static let decoded: Set<String> = [
        "anilist_authorize_url.json",
        "audio_completedListens.json",
        "audio_dailyListeningHistory.json",
        "audio_listeningTime.json",
        "audio_position.json",
        "auth_users.json",
        "books.json",
        "comic_position.json",
        "comic_reading_progression.json",
        "login.json",
        "me.json",
        "readium_manifest.json",
        "settings_login_accent_color.json",
        "settings_login_theme_mode.json",
        "userdata_bookmarks.json",
        "userdata_completedReadTimes.json",
        "userdata_dailyReadingHistory.json",
        "userdata_highlights.json",
        "userdata_library_prefs.json",
        "userdata_notes.json",
        "userdata_pageCount.json",
        "userdata_position.json",
        "userdata_readingSpeedSamples.json",
        "userdata_readingTime.json",
        "userdata_stats.json",
        "userdata_stats_weekly.json",
        "userdata_wordCount.json",
    ]

    /// Captures that are an error body rather than a payload, decoded as `APIErrorBody`. The
    /// guest account these were taken from is not an admin, and four routes reject a GET with no
    /// `manifestUrl`. Keeping them is the point: they are the real shape of a failure.
    private static let errorBodies: Set<String> = [
        "admin_users.json",
        "books_reading-progression.json",
        "settings_anilist.json",
        "settings_book_folder.json",
        "settings_readium_port.json",
        "settings_readium_url.json",
        "settings_user_data_folder.json",
        "userdata_completedListens.json",
        "userdata_dailyListeningHistory.json",
        "userdata_listeningTime.json",
    ]

    func testFixtureDirectoryResolves() throws {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: Fixture.directory.path,
            isDirectory: &isDirectory
        )
        XCTAssertTrue(
            exists && isDirectory.boolValue,
            """
            Fixture directory not found at \(Fixture.directory.path).
            Every decode test would silently fail to find its input. Fixture.directory is derived
            from #filePath, so a moved Tests/ layout breaks it.
            """
        )
    }

    func testEveryCaptureIsAccountedFor() throws {
        let onDisk = Set(try Fixture.allJSONNames())
        XCTAssertFalse(onDisk.isEmpty, "no .json captures found in \(Fixture.directory.path)")

        let accounted = Self.decoded.union(Self.errorBodies)

        let untested = onDisk.subtracting(accounted)
        XCTAssertTrue(
            untested.isEmpty,
            """
            Captures present but never decoded: \(untested.sorted()).
            Add a decode test in ModelDecodingTests and list the file in `decoded`, or list it in \
            `errorBodies` if it is an error response.
            """
        )

        let missing = accounted.subtracting(onDisk)
        XCTAssertTrue(
            missing.isEmpty,
            "Inventory lists captures that no longer exist: \(missing.sorted())"
        )
    }

    /// Every capture has to be parseable as JSON at minimum, including the ones no model claims.
    /// The scrubber rewrites these files, and it has silently produced malformed or over-rewritten
    /// output more than once.
    func testEveryCaptureIsParseableJSON() throws {
        for name in try Fixture.allJSONNames() {
            let data = try Fixture.data(name)
            XCTAssertNoThrow(
                try IshiJSON.decode(JSONValue.self, from: data),
                "\(name) is not parseable JSON"
            )
        }
    }
}
