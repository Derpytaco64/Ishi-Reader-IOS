import XCTest
@testable import IshiReader

/// Two formatters that have to agree with the website character for character -- the same stored
/// figure is shown on both, often side by side on two devices.
final class DurationFormattingTests: XCTestCase {

    // MARK: - formatDuration

    /// Every unit below the largest present one is always shown. "1h" alone would be a different
    /// statement from "1h 0m 0s" -- it reads as rounded.
    func testUnitsBelowTheLargestAreAlwaysShown() {
        XCTAssertEqual(formatDuration(3_600), "1h 0m 0s")
        XCTAssertEqual(formatDuration(3_725), "1h 2m 5s")
        XCTAssertEqual(formatDuration(60), "1m 0s")
    }

    /// And units above the largest present one are never shown, so a short session does not read
    /// as "0h 0m 9s".
    func testLeadingZeroUnitsAreOmitted() {
        XCTAssertEqual(formatDuration(9), "9s")
        XCTAssertEqual(formatDuration(0), "0s")
        XCTAssertEqual(formatDuration(599), "9m 59s")
    }

    func testLongDurationsDoNotRollOverIntoDays() {
        XCTAssertEqual(formatDuration(100 * 3_600 + 61), "100h 1m 1s")
    }

    /// Fractional seconds are truncated, not rounded, matching Kotlin's `toLong()` and
    /// JavaScript's `Math.floor` -- "9s" at 9.9 seconds, the same as the website says.
    func testFractionalSecondsAreTruncated() {
        XCTAssertEqual(formatDuration(9.9), "9s")
        XCTAssertEqual(formatDuration(59.999), "59s")
    }

    /// A negative or non-finite figure is a bug upstream, but it must not render as "-1h -1m -1s"
    /// in the middle of a book's metadata.
    func testNonsensicalInputRendersAsZero() {
        XCTAssertEqual(formatDuration(-5), "0s")
        XCTAssertEqual(formatDuration(.nan), "0s")
        XCTAssertEqual(formatDuration(.infinity), "0s")
    }

    // MARK: - formatEstimatedTime

    /// Hours and minutes only: "time left in the book" comes from a words-per-minute estimate, so
    /// showing seconds would imply precision that is not there.
    func testEstimatesAreHoursAndMinutes() {
        XCTAssertEqual(formatEstimatedTime(0), "0m")
        XCTAssertEqual(formatEstimatedTime(90), "2m", "rounded to the nearest minute, not floored")
        XCTAssertEqual(formatEstimatedTime(3_600), "1h 0m")
        XCTAssertEqual(formatEstimatedTime(5_400), "1h 30m")
    }

    func testAnEstimateUnderAMinuteIsStillShown() {
        XCTAssertEqual(formatEstimatedTime(20), "0m", "not blank, and not \"20s\"")
    }

    func testEstimateRoundingCarriesIntoTheHour() {
        // 59 minutes 45 seconds rounds to 60 minutes, which has to read as "1h 0m".
        XCTAssertEqual(formatEstimatedTime(59 * 60 + 45), "1h 0m")
    }

    func testNonsensicalEstimatesRenderAsZero() {
        XCTAssertEqual(formatEstimatedTime(-60), "0m")
        XCTAssertEqual(formatEstimatedTime(.nan), "0m")
    }

    /// Neither formatter may be locale-sensitive: a `DateComponentsFormatter` would render these
    /// in the phone's language, and the same figure would then read differently here than on the
    /// website for the same user.
    func testNeitherFormatterIsLocalised() {
        XCTAssertEqual(formatDuration(3_725), "1h 2m 5s")
        XCTAssertEqual(formatEstimatedTime(3_725), "1h 2m")
    }
}
