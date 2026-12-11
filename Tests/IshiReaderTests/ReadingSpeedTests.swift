import XCTest
@testable import IshiReader

/// The WPM estimator carries more accumulated judgement than anything else ported so far -- the
/// floor, the ceiling, the 50-sample threshold and the all-samples-implausible fallback each
/// exist because of a specific way the naive version got it wrong. A port that quietly drops one
/// of them still produces a number, just the wrong one, so each is pinned here.
final class ReadingSpeedTests: XCTestCase {

    /// `deltaWords` read in `deltaSeconds`, expressed as the wpm it implies.
    private func sample(wpm: Double, seconds: Double = 60, at timestamp: Double = 0) -> ReadingSpeedSample {
        ReadingSpeedSample(
            deltaWords: wpm * (seconds / 60),
            deltaSeconds: seconds,
            timestamp: timestamp
        )
    }

    func testNilForAnEmptyBuffer() {
        XCTAssertNil(computeCurrentWPM([]))
    }

    func testWeightedRateBelowTheTrimThreshold() {
        let samples = [sample(wpm: 200), sample(wpm: 300), sample(wpm: 250)]
        XCTAssertEqual(computeCurrentWPM(samples), 250)
    }

    /// Weighted, not a mean of rates: a long reading stretch counts for more than a short one.
    /// 100 words in 60s and 900 words in 180s is 1000 words in 4 minutes, so 250 -- not the
    /// average of 100 and 300.
    func testTheRateIsWeightedByTimeNotAveragedAcrossSamples() {
        let samples = [
            ReadingSpeedSample(deltaWords: 100, deltaSeconds: 60, timestamp: 0),
            ReadingSpeedSample(deltaWords: 900, deltaSeconds: 180, timestamp: 1),
        ]
        XCTAssertEqual(computeCurrentWPM(samples), 250)
    }

    /// Flipping past a book's cover and title pages reports thousands of words in seconds. The
    /// ceiling strains those out before the median/MAD trim, which would otherwise be out-voted
    /// by a cluster of them.
    func testImplausiblyFastSamplesAreExcluded() {
        let samples = [sample(wpm: 250), sample(wpm: 250), sample(wpm: 5000)]
        XCTAssertEqual(computeCurrentWPM(samples), 250)
    }

    /// An away-from-keyboard gap looks like very slow reading. New samples this slow are already
    /// rejected at the source, but older ones predate that guard and still sit in the buffer.
    func testImplausiblySlowSamplesAreExcluded() {
        let samples = [sample(wpm: 250), sample(wpm: 250), sample(wpm: 2)]
        XCTAssertEqual(computeCurrentWPM(samples), 250)
    }

    func testTheBoundsAreInclusive() {
        XCTAssertEqual(computeCurrentWPM([sample(wpm: 600)]), 600)
        XCTAssertEqual(computeCurrentWPM([sample(wpm: 25)]), 25)
    }

    /// The ceiling exists to stop a minority of bad data out-voting good data, not to cap a real
    /// reader. If every sample is above it, the buffer is used as-is rather than returning
    /// nothing -- otherwise a consistently very fast reader would never get an estimate at all.
    func testAllSamplesAboveTheCeilingFallBackToTheWholeBuffer() {
        let samples = [sample(wpm: 800), sample(wpm: 1000), sample(wpm: 1200)]
        XCTAssertEqual(computeCurrentWPM(samples), 1000)
    }

    /// Trimming only starts once the buffer is completely full of real samples (50 is the rolling
    /// buffer's own cap). Below that, a genuine slow read could be trimmed as an "outlier"
    /// against a handful of faster ones.
    func testOutliersAreNotTrimmedBelowFiftySamples() {
        var samples = Array(repeating: sample(wpm: 250), count: 48)
        samples.append(sample(wpm: 30))
        // 48 * 250 + 30 = 12030 words over 49 minutes = 245.5
        XCTAssertEqual(computeCurrentWPM(samples), 245)
        XCTAssertNotEqual(computeCurrentWPM(samples), 250, "the slow read must still count")
    }

    /// At 50 plausible samples the median/MAD trim engages and a slow read well outside the
    /// spread is dropped. 25 samples at 240 wpm and 24 at 260 give a median of 240 and a MAD of
    /// 10, so the 2.5-MAD band is 215...265 and the 30 wpm sample falls outside it.
    func testOutliersAreTrimmedAtFiftySamples() {
        var samples = Array(repeating: sample(wpm: 240), count: 25)
        samples += Array(repeating: sample(wpm: 260), count: 24)
        samples.append(sample(wpm: 30))
        XCTAssertEqual(samples.count, 50)

        // Survivors: 25*240 + 24*260 = 12240 words over 49 minutes.
        XCTAssertEqual(computeCurrentWPM(samples), 249)
        // Without the trim the 30 would drag this down to 245.
        XCTAssertNotEqual(computeCurrentWPM(samples), 245)
    }

    /// A buffer of identical samples has a MAD of zero. Dividing by it would make every sample
    /// infinitely far from the median and trim the lot, leaving no estimate at all -- so a zero
    /// MAD skips the trim entirely.
    func testAZeroMADLeavesTheBufferIntact() {
        let samples = Array(repeating: sample(wpm: 250), count: 60)
        XCTAssertEqual(computeCurrentWPM(samples), 250)
    }

    /// The consequence of that guard, recorded because it is surprising: 49 identical samples
    /// plus one outlier also has a MAD of zero, so the outlier is *not* trimmed and does move the
    /// estimate. Trimming needs a real spread to measure against. The Android build behaves the
    /// same way; this is a port of the behaviour, not of the intent.
    func testAnOutlierSurvivesWhenEveryOtherSampleIsIdentical() {
        var samples = Array(repeating: sample(wpm: 250), count: 49)
        samples.append(sample(wpm: 30))
        // (49*250 + 30) / 50 minutes = 245.6
        XCTAssertEqual(computeCurrentWPM(samples), 245)
    }

    // MARK: - Time remaining

    func testSecondsLeftAtAGivenPace() {
        // 100k words, half read, 250 wpm -> 50k words -> 200 minutes.
        XCTAssertEqual(
            try XCTUnwrap(computeSecondsLeft(wordCount: 100_000, wpm: 250, totalProgression: 0.5)),
            12_000,
            accuracy: 0.001
        )
    }

    /// A nil progression means the reader has not reported its first locator yet. Treating it as
    /// 0% would estimate against the entire book and overstate the time left; the website's own
    /// caller guards it the same way rather than defaulting inside the helper.
    func testSecondsLeftIsNilWhenAnyInputIsUnknown() {
        XCTAssertNil(computeSecondsLeft(wordCount: nil, wpm: 250, totalProgression: 0.5))
        XCTAssertNil(computeSecondsLeft(wordCount: 100_000, wpm: nil, totalProgression: 0.5))
        XCTAssertNil(computeSecondsLeft(wordCount: 100_000, wpm: 250, totalProgression: nil))
        XCTAssertNil(computeSecondsLeft(wordCount: 100_000, wpm: 0, totalProgression: 0.5))
        XCTAssertNil(computeSecondsLeft(wordCount: 100_000, wpm: -5, totalProgression: 0.5))
    }

    func testSecondsLeftIsZeroAtTheEndOfABook() {
        XCTAssertEqual(computeSecondsLeft(wordCount: 100_000, wpm: 250, totalProgression: 1), 0)
    }
}
