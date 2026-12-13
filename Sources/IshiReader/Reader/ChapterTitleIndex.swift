import Foundation
import ReadiumShared

/// One row of a flattened table of contents.
public struct TOCEntry: Identifiable, Hashable, Sendable {
    /// Its place in the flattened list, which is also its order on screen.
    public let id: Int
    public let title: String
    /// Nesting level, 0 for a top-level chapter. Drives nothing but the indent.
    public let depth: Int
    public let link: Link
}

/// Answers "which chapter is this locator in?".
///
/// The rule, ported from Android: the last table-of-contents entry -- in flattened document
/// order, so nested sub-sections count too -- whose target resource does not come *after* the
/// locator's own resource in the reading order. That is "which TOC entry's span of the book
/// contains this position", which is what a reader means by a chapter title even when the TOC
/// nests sub-headings under a parent chapter.
///
/// **Built once, not computed per lookup, and that is the whole point.** The obvious
/// implementation walks the flattened TOC per call and asks the reading order for each entry's
/// index, which is a fresh linear scan whose every comparison normalises both URLs. Android
/// measured that on a 555-resource book with a 551-entry TOC: roughly 150,000 such comparisons
/// per call, over a million allocations, and 1.7s frames on the UI thread -- called on every page
/// turn. Resolving the whole mapping up front makes each lookup a hash and an array read.
public struct ChapterTitleIndex: Sendable {

    /// Normalised URL string to the *first* reading-order index carrying it, so that earlier
    /// entries win -- matching the `firstIndexWithHREF` this replaces.
    ///
    /// The *string*, where the Android original keys on the URL object and explains at length why
    /// the string alone would be wrong there. It does not carry over: Swift's `AnyURL ==` is
    /// deprecated precisely because it is `lhs.string == rhs.string` and nothing more, so keying
    /// on the value would buy no extra precision and would emit a deprecation warning at every
    /// lookup. `Link.url()` already returns a normalised URL, and the toolkit's own
    /// `firstIndexWithHREF` compares normalised strings, so this matches what it would have said.
    private let resourceIndexByURL: [String: Int]

    /// The answer for every reading-order index, resolved once. A chapter title depends only on
    /// which *resource* a locator is in, never on where inside it, so this covers every locator
    /// the book can produce.
    private let titleByResourceIndex: [String?]

    public init(readingOrder: [Link], tableOfContents: [TOCEntry]) {
        var indexByURL: [String: Int] = [:]
        for (index, link) in readingOrder.enumerated() {
            // First wins.
            let key = link.url().normalized.string
            if indexByURL[key] == nil { indexByURL[key] = index }
        }
        resourceIndexByURL = indexByURL

        // Entries pointing outside the reading order are dropped, as the original scan did.
        let tocTargets: [(index: Int, title: String?)] = tableOfContents.compactMap { entry in
            guard let index = indexByURL[entry.link.url().normalized.string] else { return nil }
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return (index, title.isEmpty ? nil : title)
        }

        // The per-resource scan is replayed rather than collapsed into one pass. The running
        // "best" may only move forward, so a TOC whose entries are not themselves in reading
        // order resolves differently depending on which resource is being asked about -- that
        // cannot be reduced to a single sweep without changing the answer. O(readingOrder x toc),
        // paid once at construction with no allocation.
        titleByResourceIndex = (0 ..< readingOrder.count).map { resourceIndex in
            var best: String?
            var bestIndex = -1
            for (index, title) in tocTargets where index >= bestIndex && index <= resourceIndex {
                bestIndex = index
                best = title
            }
            return best
        }
    }

    /// The chapter containing this locator, or nil when the TOC does not cover it -- or the entry
    /// that does has no title, which is common in EPUBs whose nav document carries empty labels.
    public func title(for locator: Locator) -> String? {
        // A locator's href can carry a fragment the reading order's does not, which is the
        // ordinary case for a TOC entry pointing at a heading inside a chapter.
        let href = locator.href.normalized
        guard let index = resourceIndexByURL[href.string]
            ?? resourceIndexByURL[href.removingQuery().removingFragment().string]
        else { return nil }
        guard titleByResourceIndex.indices.contains(index) else { return nil }
        return titleByResourceIndex[index]
    }
}

public extension TOCEntry {
    /// A publication's table of contents as a flat list, depth-first, each row knowing how deep
    /// it sits.
    ///
    /// Flat rather than nested because both consumers want it that way: the panel renders one
    /// scrolling list with indents, and the chapter-title rule is defined over document order.
    /// Entries with no usable title are dropped -- a blank row is not a destination -- but their
    /// children are kept and keep their own depth, so a titleless wrapper does not take a whole
    /// chapter's sub-sections with it.
    static func flatten(_ links: [Link]) -> [TOCEntry] {
        var entries: [TOCEntry] = []

        func walk(_ links: [Link], depth: Int) {
            for link in links {
                let title = (link.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty {
                    entries.append(
                        TOCEntry(id: entries.count, title: title, depth: depth, link: link)
                    )
                }
                if !link.children.isEmpty {
                    walk(link.children, depth: title.isEmpty ? depth : depth + 1)
                }
            }
        }

        walk(links, depth: 0)
        return entries
    }

    /// The reading order as a fallback table of contents.
    ///
    /// An EPUB with no nav document at all produces an empty TOC, and a panel that opens empty is
    /// worse than one listing resources: a reader can still use "4 of 12" to get about. Titles
    /// come from the reading order's own link titles where it has them, and are numbered where it
    /// does not.
    static func fromReadingOrder(_ links: [Link]) -> [TOCEntry] {
        links.enumerated().map { index, link in
            let title = (link.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return TOCEntry(
                id: index,
                title: title.isEmpty ? "Section \(index + 1)" : title,
                depth: 0,
                link: link
            )
        }
    }
}
