import Foundation

public extension Array where Element == Book {
    /// Case-insensitive substring match against title, author, series name and any tag,
    /// OR-combined.
    ///
    /// Matches the website's own predicate exactly, and searches the already-fetched library
    /// rather than calling a server endpoint -- there isn't one. That is also why it works
    /// offline, which for a self-hosted reader is most of the time.
    ///
    /// A blank query returns nothing rather than everything: this drives a search *results* view,
    /// where showing the entire library for an empty field would read as "no matches found among
    /// 504 books".
    func matching(_ query: String) -> [Book] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }

        return filter { book in
            book.title.localizedCaseInsensitiveContains(needle)
                || book.author.localizedCaseInsensitiveContains(needle)
                || book.series?.name.localizedCaseInsensitiveContains(needle) == true
                || book.tags.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }
}
