import XCTest
@testable import IshiReader

/// One rounding rule and one formatter for every percentage in the app. Worth asserting because
/// the failure mode is cosmetic but pervasive: get this wrong and "67%" and "67.3%" appear beside
/// each other for the same book.
final class ProgressTests: XCTestCase {

    func testRoundPercentClampsAndRoundsToOneDecimal() {
        XCTAssertEqual(roundPercent(0), 0)
        XCTAssertEqual(roundPercent(1), 100)
        XCTAssertEqual(roundPercent(0.757), 75.7)
        XCTAssertEqual(roundPercent(0.1187), 11.9)
        XCTAssertEqual(roundPercent(0.99999), 100)

        // Out-of-range input comes from the server and from arithmetic on empty buckets alike.
        XCTAssertEqual(roundPercent(-0.5), 0)
        XCTAssertEqual(roundPercent(2), 100)
    }

    func testFormatPercentIsAlwaysOneDecimalAndNeverLocalised() {
        XCTAssertEqual(formatPercent(0.757), "75.7%")
        XCTAssertEqual(formatPercent(0), "0.0%")
        XCTAssertEqual(formatPercent(1), "100.0%")
        // The decimal separator must be a dot regardless of device locale: the website uses
        // toFixed(1), and a comma here would not match it.
        XCTAssertTrue(formatPercent(0.5).contains("."))
    }

    /// A 0/0 division in an empty reading-history bucket produces NaN, and "nan%" in the UI is
    /// worse than "0.0%".
    /// Note that non-finite means zero, *not* clamped: `+infinity` renders as "0.0%", not
    /// "100.0%". That is what the Kotlin does (`takeIf { isFinite() } ?: 0.0` runs before the
    /// clamp), and it is the better reading anyway -- an infinite fraction is a division bug, and
    /// claiming the book is finished is a more confident lie than claiming it is unstarted.
    func testFormatPercentTreatsNonFiniteInputAsZeroNotClamped() {
        XCTAssertEqual(formatPercent(.nan), "0.0%")
        XCTAssertEqual(formatPercent(.infinity), "0.0%")
        XCTAssertEqual(formatPercent(-.infinity), "0.0%")

        // Finite out-of-range input *is* clamped -- only non-finite input shortcuts to zero.
        XCTAssertEqual(formatPercent(2), "100.0%")
        XCTAssertEqual(formatPercent(-1), "0.0%")
    }

    func testProgressionIsReadFromARealLocator() throws {
        let locator = try XCTUnwrap(
            try Fixture.decode(HighlightsResponse.self, from: "userdata_highlights.json")
                .items.first?.locator
        )
        XCTAssertEqual(try XCTUnwrap(progressionFromLocator(locator)), 0.1187, accuracy: 1e-9)
        XCTAssertEqual(percentFromLocator(locator), 11.9)
    }

    /// `progression` and `totalProgression` are not the same number -- the first is within the
    /// current resource, the second across the whole publication. Reading the wrong one shows a
    /// chapter's progress as the book's.
    func testProgressionUsesTotalProgressionNotResourceProgression() {
        let locator: JSONValue = [
            "locations": ["progression": 0.9, "totalProgression": 0.1]
        ]
        XCTAssertEqual(progressionFromLocator(locator), 0.1)
    }

    func testProgressionIsNilForAMissingOrMalformedLocator() {
        XCTAssertNil(progressionFromLocator(nil))
        XCTAssertNil(progressionFromLocator(.null))
        XCTAssertNil(progressionFromLocator(["locations": [:]]))
        XCTAssertNil(progressionFromLocator(["locations": "not an object"]))
        XCTAssertNil(progressionFromLocator(["locations": ["totalProgression": "0.5"]]),
                     "a string must not be coerced into a progression")
    }

    /// An integer 0 and a double 0.0 both turn up on this wire for the same field.
    func testProgressionAcceptsAnIntegerZero() throws {
        let locator = try XCTUnwrap(
            try Fixture.decode(PositionResponse.self, from: "userdata_position.json").locator
        )
        XCTAssertEqual(progressionFromLocator(locator), 0)
    }

    /// Zero progress is reported as "no progress at all" rather than "0%", which is what keeps an
    /// unopened book out of Continue Reading.
    func testPercentIsNilAtZeroProgress() {
        XCTAssertNil(percentFromLocator(["locations": ["totalProgression": 0]]))
        XCTAssertNil(percentFromLocator(["locations": ["totalProgression": 0.00001]]))
        XCTAssertEqual(percentFromLocator(["locations": ["totalProgression": 0.0005]]), 0.1)
    }
}
