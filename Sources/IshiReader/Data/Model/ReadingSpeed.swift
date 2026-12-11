import Foundation

/// Hard sanity ceiling on a single sample's implied wpm, applied before the median/MAD trim.
///
/// Median/MAD is a majority-wins statistic -- it has no way to know which side of a split is the
/// real reading pace. If enough inhuman-fast samples (flipping past a book's cover and title
/// pages, say) land in the buffer together they can outnumber genuine reading and make *that* the
/// outlier that gets trimmed. This ceiling removes anything no human pace could produce before
/// the trim runs, so it cannot be out-voted by a cluster of bad data.
private let plausibleWPMCeiling: Double = 600

/// Companion floor to the ceiling above. New samples this slow are already kept out of the
/// buffer at the source (an away-from-keyboard gap, not real reading), but this also strains out
/// any sample that predates that guard, so the global average cannot be dragged down by
/// non-reading time either.
private let plausibleWPMFloor: Double = 25

/// Below 50 samples, a simple weighted rate. At 50 and above, a median/MAD outlier-trimmed
/// weighted rate -- mirroring the website's `computeCurrentWpm`. 50 is the rolling buffer's own
/// cap, so trimming never kicks in until the buffer is completely full of real samples;
/// otherwise an early, still-warming-up buffer could have a genuine read trimmed out as an
/// "outlier" against only a handful of other samples.
///
/// Shared by the live in-reader tracker and the book-detail screen's point-in-time estimate, so
/// both agree on the same pace for the same buffer.
public func computeCurrentWPM(_ samples: [ReadingSpeedSample], source: String = "?") -> Int? {
    guard !samples.isEmpty else { return nil }

    let rates = samples.map { $0.deltaWords / ($0.deltaSeconds / 60) }
    let plausible = rates.indices.filter {
        rates[$0] >= plausibleWPMFloor && rates[$0] <= plausibleWPMCeiling
    }
    // If literally every sample is above the ceiling (a consistently very fast reader), fall back
    // to the whole buffer rather than returning nothing -- the ceiling exists to stop a minority
    // of bad data out-voting good data, not to cap a real reader's pace.
    let pool = plausible.isEmpty ? Array(rates.indices) : plausible

    // `source` identifies which caller triggered this. The sample buffer is cross-book and
    // writable from more than one place, so a bare buffer-size log cannot tell a genuine buffer
    // shrink apart from two callers interleaving.
    Log.stats.debug(
        "wpm [\(source, privacy: .public)] buffer=\(samples.count) plausible=\(plausible.count)"
    )

    var survivorIndices = pool
    if pool.count >= 50 {
        let poolRates = pool.map { rates[$0] }
        let median = medianOf(poolRates.sorted())
        let mad = medianOf(poolRates.map { abs($0 - median) }.sorted())
        if mad > 0 {
            survivorIndices = pool.filter { abs(rates[$0] - median) / mad <= 2.5 }
            Log.stats.debug(
                "wpm trim median=\(median) mad=\(mad) survivors=\(survivorIndices.count)/\(pool.count)"
            )
        }
    }

    let survivors = survivorIndices.map { samples[$0] }
    let totalWords = survivors.reduce(0) { $0 + $1.deltaWords }
    let totalMinutes = survivors.reduce(0) { $0 + $1.deltaSeconds } / 60
    guard totalMinutes > 0 else { return nil }
    return Int(totalWords / totalMinutes)
}

private func medianOf(_ sorted: [Double]) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let mid = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}

/// Estimated seconds remaining in the book at the given pace.
///
/// A nil `totalProgression` means "position not known yet" -- the reader has not reported its
/// first locator this session. Treating that as 0% would estimate against the *entire* book's
/// word count and wildly overstate the time left until a real locator arrives, so it returns nil
/// instead. The website's own caller guards this the same way rather than defaulting inside the
/// helper.
public func computeSecondsLeft(wordCount: Double?, wpm: Int?, totalProgression: Double?) -> Double? {
    guard let words = wordCount,
          let wpm, wpm > 0,
          let progression = totalProgression
    else { return nil }
    let wordsRemaining = words * (1 - progression)
    return wordsRemaining / Double(wpm) * 60
}
