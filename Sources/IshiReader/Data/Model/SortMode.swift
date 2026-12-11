import Foundation

/// Mirrors Ishi-Read's `sortPublications.ts` -- same six modes, same default, same labels.
public enum SortMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case addedNewest
    case addedOldest
    case titleAsc
    case titleDesc
    case authorAsc
    case authorDesc

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .addedNewest: return "Date Added (Newest)"
        case .addedOldest: return "Date Added (Oldest)"
        case .titleAsc: return "Title (A\u{2013}Z)"
        case .titleDesc: return "Title (Z\u{2013}A)"
        case .authorAsc: return "Author (A\u{2013}Z)"
        case .authorDesc: return "Author (Z\u{2013}A)"
        }
    }
}

public let defaultSortMode = SortMode.addedNewest

public extension Array where Element == Book {
    /// `addedAt` lets a shelf view sort by "date added to this shelf" rather than "date added to
    /// the library" -- the two differ, and `ShelfBookEntry` carries the former.
    ///
    /// Two details are deliberate rather than incidental:
    ///
    /// * `localizedCompare` and not `localizedStandardCompare`. The website sorts with a bare
    ///   `localeCompare()`, which is not numeric-aware, so "Volume 10" sorts before "Volume 2"
    ///   there. `localizedStandardCompare` would be the nicer ordering but it would disagree with
    ///   both other clients for the same library.
    /// * The sort is made stable by falling back to the original index. JavaScript's `sort` and
    ///   Kotlin's `sortedWith` are both stable, Swift's `sort` is not, so without this the books
    ///   of one author would come out in a different order here than on the website.
    func sorted(
        by mode: SortMode,
        addedAt: (Book) -> Double? = { $0.addedAt }
    ) -> [Book] {
        enumerated()
            .sorted { lhs, rhs in
                switch mode {
                case .titleAsc:
                    let order = lhs.element.title.localizedCompare(rhs.element.title)
                    if order != .orderedSame { return order == .orderedAscending }
                case .titleDesc:
                    let order = rhs.element.title.localizedCompare(lhs.element.title)
                    if order != .orderedSame { return order == .orderedAscending }
                case .authorAsc:
                    let order = lhs.element.author.localizedCompare(rhs.element.author)
                    if order != .orderedSame { return order == .orderedAscending }
                case .authorDesc:
                    let order = rhs.element.author.localizedCompare(lhs.element.author)
                    if order != .orderedSame { return order == .orderedAscending }
                case .addedNewest:
                    let left = addedAt(lhs.element) ?? 0
                    let right = addedAt(rhs.element) ?? 0
                    if left != right { return left > right }
                case .addedOldest:
                    let left = addedAt(lhs.element) ?? 0
                    let right = addedAt(rhs.element) ?? 0
                    if left != right { return left < right }
                }
                return lhs.offset < rhs.offset
            }
            // `.map(\.element)` would be nicer but key paths cannot address tuple members.
            .map { $0.element }
    }
}
