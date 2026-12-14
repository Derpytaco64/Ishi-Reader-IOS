import SwiftUI
import ReadiumShared

/// The in-reader annotations panel: one list of everything, filtered and in book order.
///
/// Ports the website's `AnnotationsContent` and Android's `AnnotationsPanelSheet` -- the same
/// all/highlights/bookmarks/notes filter, the same book-order sort with a reverse toggle, the same
/// tap-to-jump, and the same "bookmark this page" action in the header. No search and no chapter
/// grouping, because the website's own panel has neither.
///
/// **Deleting is a swipe, where Android has a trash button on every row.** A row here is a jump
/// target, and a destructive button sitting inside a tappable row is a mis-tap waiting to happen;
/// `swipeActions` is what a reader reaches for in an iOS list and it cannot be hit by accident.
/// The cost is honest: a swipe affordance cannot be seen in a screenshot, so the review discipline
/// that carried Phase 3 is blind to this one and the device test is the only check on it.
struct AnnotationsPanel: View {

    let highlights: [StoredHighlight]
    let bookmarks: [StoredBookmark]
    let notes: [StoredNote]
    let isLoading: Bool

    /// For the location label on each row, in the same words the reader's own footer uses.
    let totalPositions: Int?
    let pageCount: DynamicPageCount?
    /// Best-effort chapter titles for rows stored without one -- see `AnnotationRows.rows`.
    var chapterTitleFor: (Locator) -> String? = { _ in nil }

    let onJump: (Locator) -> Void
    let onDelete: (AnnotationRow) -> Void
    let onEditNote: (AnnotationRow) -> Void
    let onBookmarkThisPage: () -> Void

    /// Local, and reset when the panel is dismissed -- the same as Android's `remember`. A reader
    /// who filtered to Notes last time is not still looking for notes a chapter later.
    @State private var filter: AnnotationFilter = .all
    @State private var descending = false

    @Environment(\.dismiss) private var dismiss

    private var rows: [AnnotationRow] {
        AnnotationRows.rows(
            highlights: highlights,
            bookmarks: bookmarks,
            notes: notes,
            filter: filter,
            descending: descending,
            chapterTitleFor: chapterTitleFor
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Show", selection: $filter) {
                    ForEach(AnnotationFilter.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

                content
            }
            .navigationTitle("Annotations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onBookmarkThisPage) {
                        Image(systemName: "bookmark")
                    }
                    .accessibilityLabel("Bookmark this page")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button { descending.toggle() } label: {
                        Image(systemName: descending ? "arrow.down" : "arrow.up")
                    }
                    .accessibilityLabel(descending ? "Sort from the end of the book" : "Sort from the start of the book")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            Spacer(minLength: 0)
            ProgressView()
            Spacer(minLength: 0)
        } else if rows.isEmpty {
            Spacer(minLength: 0)
            // Names what is missing rather than saying "nothing here": the filter is right above
            // it, and a reader who has highlights but no notes should be told which they are
            // looking at.
            Text(filter == .all ? "No annotations yet" : "No \(filter.title.lowercased()) yet")
                .font(.subheadline)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
            Spacer(minLength: 0)
        } else {
            List(rows) { row in
                AnnotationRowView(
                    row: row,
                    locationLabel: AnnotationRows.locationLabel(
                        locator: row.locator,
                        totalPositions: totalPositions,
                        pageCount: pageCount
                    )
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    if let locator = row.locator { onJump(locator) }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { onDelete(row) } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                // Editing from the leading edge, so the destructive action keeps the side a
                // reader's thumb already associates with deleting a row.
                .swipeActions(edge: .leading) {
                    if row.kind == .note {
                        Button { onEditNote(row) } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.accentColor)
                    }
                }
            }
            .listStyle(.plain)
        }
    }
}

/// One row. Deliberately dumb -- it is handed the location label rather than working it out, so
/// that the panel and the book detail screen cannot come to word it differently.
struct AnnotationRowView: View {

    let row: AnnotationRow
    let locationLabel: String?

    /// A text-less bookmark or highlight falls back to its chapter title as its own excerpt, so
    /// the meta line below omits the chapter rather than printing it twice.
    private var usesChapterAsExcerpt: Bool {
        row.kind != .note && row.quote == nil && row.chapterTitle != nil
    }

    private var excerpt: String {
        switch row.kind {
        case .note:
            return row.noteText ?? ""
        case .highlight, .bookmark:
            return row.quote ?? row.chapterTitle ?? row.locator?.href.normalized.string ?? ""
        }
    }

    private var meta: String {
        [
            usesChapterAsExcerpt ? nil : row.chapterTitle,
            locationLabel,
            row.kind == .note
                ? "Last edited " + AnnotationRows.timestamp(row.updatedAt ?? row.createdAt)
                : AnnotationRows.timestamp(row.createdAt),
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            badge
                .frame(width: 16, height: 16)
                // Aligns with the first line of text rather than the top of the row, which for a
                // two-line excerpt would leave it floating above the words it belongs to.
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(excerpt)
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurface)
                    .lineLimit(2)

                // A note anchored to a passage shows both: the note is what the reader wrote, the
                // quote is what they wrote it about, and either alone is half the record.
                if row.kind == .note, let quote = row.quote {
                    Text("\u{201C}\(quote)\u{201D}")
                        .font(.caption)
                        .italic()
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        .lineLimit(2)
                }

                if !meta.isEmpty {
                    Text(meta)
                        .font(.caption2)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        // Two, not one. Three facts -- chapter, place in the book, time -- do not
                        // fit on one caption line at phone width, and the one being cut off was
                        // always the timestamp: "Last edited Dec 8, 2025 at..." says less than
                        // nothing. Android truncates here too.
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// What kind of thing this row is. Android shows a swatch for highlights and nothing at all
    /// for the other two, which leaves a bookmark row and a note row looking identical.
    ///
    /// **A decoration tint is a fill behind text, not a colour to draw with.** The bookmark's
    /// orange survives being a glyph; the note's neutral grey does not -- #B0B0B0 on white is
    /// about 2.2:1, a smudge rather than an icon, and the first capture of this panel showed
    /// exactly that. Notes use the ordinary secondary content colour instead, so the badge is
    /// legible in both appearances while the page keeps its own neutral tint.
    @ViewBuilder
    private var badge: some View {
        switch row.kind {
        case .highlight:
            Circle().fill((row.color ?? .fallback).color)
        case .bookmark:
            Image(systemName: "bookmark.fill")
                .font(.caption2)
                .foregroundStyle(Color(hex: AnnotationTint.bookmark))
        case .note:
            Image(systemName: "note.text")
                .font(.caption2)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
        }
    }
}
