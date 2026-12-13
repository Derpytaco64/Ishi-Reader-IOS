import Foundation
import ReadiumShared

/// Which of the three lists the panel is showing.
public enum AnnotationFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case highlights
    case bookmarks
    case notes

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// One line in the annotations panel, whichever of the three lists it came from.
///
/// Flattened into a single row type for the same reason Android does it: the panel's filter,
/// its sort and its layout are identical across the three, and three parallel lists would have to
/// be interleaved by the view anyway -- which is where the sort would quietly go wrong.
public struct AnnotationRow: Identifiable, Equatable, Sendable {

    public enum Kind: Sendable {
        case highlight
        case bookmark
        case note
    }

    public let id: String
    public let kind: Kind
    /// Nil when the stored locator is not one this build can parse. The row is still listed --
    /// see ``AnnotationRows/rows(highlights:bookmarks:notes:filter:descending:chapterTitleFor:)``
    /// -- but it cannot be jumped to.
    public let locator: Locator?
    public let createdAt: Double
    public let updatedAt: Double?
    public let chapterTitle: String?
    /// Highlights only.
    public let color: HighlightColor?
    /// Notes only.
    public let noteText: String?
    /// The passage the annotation covers, when the locator carried one.
    public let quote: String?

    public var canJump: Bool { locator != nil }
}

public enum AnnotationRows {

    /// Builds the panel's rows: filtered, then sorted into **book order**.
    ///
    /// Book order, not creation time -- `position`, then `totalProgression`, then `progression`,
    /// which is what Android sorts on. The list reads as a walk through the book, and the panel's
    /// toggle reverses that rather than switching to newest-first. Timestamps are shown on every
    /// row and sorted on by nothing. (The Markdown export is the opposite and deliberately so: a
    /// document of one's own notes is a record of writing them, so it goes oldest first.)
    ///
    /// `chapterTitleFor` is a best-effort fallback for annotations stored before their chapter
    /// title was resolved at creation time, or written by a client that stored none. Re-deriving
    /// it from the publication's own table of contents means those rows heal themselves the next
    /// time the panel is opened, with no migration. Callers with no publication to hand -- the
    /// book detail screen, which never parses one -- pass nothing and keep whatever was stored.
    public static func rows(
        highlights: [StoredHighlight],
        bookmarks: [StoredBookmark],
        notes: [StoredNote],
        filter: AnnotationFilter = .all,
        descending: Bool = false,
        chapterTitleFor: (Locator) -> String? = { _ in nil }
    ) -> [AnnotationRow] {
        var rows: [AnnotationRow] = []

        if filter == .all || filter == .highlights {
            for highlight in highlights {
                let locator = highlight.locator.flatMap(LocatorBridge.locator(from:))
                rows.append(
                    AnnotationRow(
                        id: highlight.id,
                        kind: .highlight,
                        locator: locator,
                        createdAt: highlight.createdAt,
                        updatedAt: nil,
                        chapterTitle: resolved(highlight.chapterTitle, locator, chapterTitleFor),
                        color: HighlightColor(id: highlight.color),
                        noteText: nil,
                        quote: locator?.text.highlight
                    )
                )
            }
        }

        if filter == .all || filter == .bookmarks {
            for bookmark in bookmarks {
                let locator = bookmark.locator.flatMap(LocatorBridge.locator(from:))
                rows.append(
                    AnnotationRow(
                        id: bookmark.id,
                        kind: .bookmark,
                        locator: locator,
                        createdAt: bookmark.createdAt,
                        updatedAt: nil,
                        chapterTitle: resolved(bookmark.chapterTitle, locator, chapterTitleFor),
                        color: nil,
                        noteText: nil,
                        quote: locator?.text.highlight
                    )
                )
            }
        }

        if filter == .all || filter == .notes {
            for note in notes {
                let locator = note.locator.flatMap(LocatorBridge.locator(from:))
                rows.append(
                    AnnotationRow(
                        id: note.id,
                        kind: .note,
                        locator: locator,
                        createdAt: note.createdAt,
                        updatedAt: note.updatedAt,
                        chapterTitle: resolved(note.chapterTitle, locator, chapterTitleFor),
                        color: nil,
                        noteText: note.text,
                        quote: locator?.text.highlight
                    )
                )
            }
        }

        let sorted = rows.sorted { left, right in
            let a = order(of: left)
            let b = order(of: right)
            if a.position != b.position { return a.position < b.position }
            if a.total != b.total { return a.total < b.total }
            if a.progression != b.progression { return a.progression < b.progression }
            // A stable tiebreak, so two annotations on the same spot do not swap places between
            // one opening of the panel and the next.
            return left.id < right.id
        }

        return descending ? sorted.reversed() : sorted
    }

    private static func order(of row: AnnotationRow) -> (position: Int, total: Double, progression: Double) {
        (
            row.locator?.locations.position ?? 0,
            row.locator?.locations.totalProgression ?? 0,
            row.locator?.locations.progression ?? 0
        )
    }

    private static func resolved(
        _ stored: String?,
        _ locator: Locator?,
        _ chapterTitleFor: (Locator) -> String?
    ) -> String? {
        if let stored, !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stored
        }
        return locator.flatMap(chapterTitleFor)
    }

    /// Where in the book a row is, in the same words the footer uses.
    ///
    /// Prefers the layout-aware page count over the coarse `positions()`-derived one for the
    /// reason `exactPageFraction` documents -- chapters vary in length, so the two genuinely
    /// disagree -- then falls back to the percent, and finally to nothing at all for an
    /// annotation whose locator this build could not read.
    public static func locationLabel(
        locator: Locator?,
        totalPositions: Int?,
        pageCount: DynamicPageCount?
    ) -> String? {
        guard let locator else { return nil }

        if let total = pageCount?.totalPages, let page = pageCount?.page(for: locator) {
            return "\(page) of \(total)"
        }
        if let position = locator.locations.position, let totalPositions {
            return "\(position) of \(totalPositions)"
        }
        guard let progression = locator.locations.totalProgression else { return nil }
        return formatPercent(progression)
    }

    /// Medium date, short time -- the website's `formatTimestamp.ts`, which is
    /// `Intl.DateTimeFormat` with those two, and `DateFormatter`'s own medium/short are the same
    /// idea in the same locale.
    public static func timestamp(_ epochMillis: Double) -> String {
        formatter.string(from: Millis.date(Int64(epochMillis)))
    }

    /// Built once. A `DateFormatter` is expensive to construct and a panel can hold a hundred
    /// rows, each of which asks for one of these.
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
