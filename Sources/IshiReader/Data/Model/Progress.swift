import Foundation

// Ports Progress.kt. One formatter and one rounding rule for every percentage the app shows, so
// "67%" and "67.3%" can never appear side by side for what is meant to be the same number.

/// The raw 0...1 `locations.totalProgression` a saved locator carries, for callers (like the
/// "time left in book" estimate) that need the fraction itself rather than a display string.
public func progressionFromLocator(_ locator: JSONValue?) -> Double? {
    locator?["locations"]?["totalProgression"]?.doubleValue
}

/// A saved locator's progress as a 0...100 percent, matching the website's ReadProgressDial
/// calculation exactly. Nil when there is no progress yet -- callers treat that the same as 0%.
public func percentFromLocator(_ locator: JSONValue?) -> Double? {
    guard let totalProgression = progressionFromLocator(locator) else { return nil }
    let percent = roundPercent(totalProgression)
    return percent > 0 ? percent : nil
}

/// 0...1 fraction to a 0...100 percent, clamped and rounded to one decimal place. The shared
/// rounding every percentage figure goes through -- including the exact percent persisted
/// alongside a saved position -- so a given fraction always renders as the same number no matter
/// which caller formats it.
public func roundPercent(_ fraction: Double) -> Double {
    (min(1, max(0, fraction)) * 1000).rounded() / 10
}

/// One-decimal percent string for a 0...1 fraction, e.g. "75.7%". Clamps to 0...100 and treats a
/// non-finite input (a 0/0 division in an empty reading-history bucket, say) as 0%.
///
/// Deliberately *not* locale-formatted. Kotlin's `String.format` picks up the default locale and
/// would render "75,7%" in much of Europe; the website uses `toFixed(1)`, which never does. This
/// matches the website.
public func formatPercent(_ fraction: Double) -> String {
    let safe = fraction.isFinite ? fraction : 0
    return String(format: "%.1f%%", roundPercent(safe))
}
