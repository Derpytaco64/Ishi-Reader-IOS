import Foundation

/// Insensitive to case *and* to diacritics.
///
/// One deliberate divergence from the other two clients. The website uses
/// `toLowerCase().includes()` and Android uses `contains(ignoreCase = true)`; neither folds
/// accents, so searching "bronte" finds nothing in a library containing "Charlotte Brontë". This
/// does find it.
///
/// Worth diverging on because the cost is asymmetric: a search is a local, read-only view, so a
/// broader match can only ever show the user a book they were looking for. Nothing is written,
/// nothing syncs, and no other client can disagree about any stored value as a result. (That
/// reasoning does not extend to sorting, where the three clients deliberately agree -- see
/// `SortMode`.)
private let searchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

private extension String {
    func containsSearchTerm(_ needle: String) -> Bool {
        range(of: needle, options: searchOptions, range: nil, locale: .current) != nil
    }
}

public extension Array where Element == Book {
    /// Substring match against title, author, series name and any tag, OR-combined.
    ///
    /// Matches the website's own predicate field for field, and searches the already-fetched
    /// library rather than calling a server endpoint -- there isn't one. That is also why it
    /// works offline, which for a self-hosted reader is a lot of the time.
    ///
    /// A blank query returns nothing rather than everything: this drives a search *results* view,
    /// where showing the entire library for an empty field would read as "no matches found among
    /// 504 books".
    func matching(_ query: String) -> [Book] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }

        return filter { book in
            book.title.containsSearchTerm(needle)
                || book.author.containsSearchTerm(needle)
                || book.series?.name.containsSearchTerm(needle) == true
                || book.tags.contains { $0.containsSearchTerm(needle) }
        }
    }
}
