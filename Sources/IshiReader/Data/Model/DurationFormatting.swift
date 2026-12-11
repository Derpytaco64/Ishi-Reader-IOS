import Foundation

/// Elapsed time, exactly: every unit below the largest present one is always shown, so "1h 0m 7s"
/// rather than "1h". Ports the website's `formatFullReadingTime`.
///
/// Deliberately not a `DateComponentsFormatter`: that one localises its unit names and drops
/// zero components, which would render the same stored figure differently here than on the
/// website, and differently again depending on the phone's language.
public func formatDuration(_ totalSeconds: Double) -> String {
    let whole = Int64(max(0, totalSeconds.isFinite ? totalSeconds : 0))
    let hours = whole / 3600
    let minutes = (whole % 3600) / 60
    let seconds = whole % 60

    var parts: [String] = []
    if hours > 0 { parts.append("\(hours)h") }
    if hours > 0 || minutes > 0 { parts.append("\(minutes)m") }
    parts.append("\(seconds)s")
    return parts.joined(separator: " ")
}

/// Hours and minutes only, rounded to the nearest minute. Ports the website's
/// `formatEstimatedTime`.
///
/// "Time left in the book" is derived from a words-per-minute estimate, so it is approximate by
/// construction; showing seconds would imply precision that is not there.
public func formatEstimatedTime(_ totalSeconds: Double) -> String {
    let safe = totalSeconds.isFinite ? max(0, totalSeconds) : 0
    let totalMinutes = Int64((safe / 60).rounded())
    let hours = totalMinutes / 60
    let minutes = totalMinutes % 60
    return hours == 0 ? "\(minutes)m" : "\(hours)h \(minutes)m"
}
