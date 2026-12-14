import SwiftUI

/// Home: four shelves, in the order and visibility the user's stored preferences ask for.
public struct HomeScreen: View {

    @State private var model: HomeViewModel
    private let settings: AppSettings
    private let onSelect: (Book) -> Void

    public init(model: HomeViewModel, settings: AppSettings, onSelect: @escaping (Book) -> Void) {
        self._model = State(initialValue: model)
        self.settings = settings
        self.onSelect = onSelect
    }

    public var body: some View {
        HomeContent(model: model, settings: settings, onSelect: onSelect)
            .task { await model.refresh() }
    }
}

/// The rendering, with no loading of its own, so the screenshot harness can capture each state --
/// `ImageRenderer` does not run `.task`.
struct HomeContent: View {

    /// Whether each book is on this device, and whether that matters right now. From the
    /// environment, because the answer is one directory listing shared by every grid.
    @Environment(\.bookAvailability) private var availability

    let model: HomeViewModel
    let settings: AppSettings
    let onSelect: (Book) -> Void

    private var itemWidth: CGFloat { CGFloat(settings.coverSize.minWidth) }
    private var accent: Color { IshiTheme.accent(settings.accentColor) }

    /// Cover URLs resolved once per render, keyed by `Book.url`. The shelf views are handed a
    /// plain dictionary rather than a closure back into the view model: they are rendered inside
    /// lazy stacks, and a lookup is the one thing they should not have to be isolated for.
    private var coverURLs: [String: URL] {
        var urls: [String: URL] = [:]
        for book in model.continueReading.map(\.book) + model.lastSeriesRead
            + model.recentlyAdded + model.myLibrary {
            if urls[book.url] == nil, let url = model.coverURL(for: book) {
                urls[book.url] = url
            }
        }
        return urls
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(IshiTheme.background)
            .navigationTitle("Home")
            .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading && model.isEmpty {
            ProgressView().controlSize(.large)
        } else if let errorMessage = model.errorMessage, model.isEmpty {
            Text(errorMessage)
                .font(.subheadline)
                .foregroundStyle(IshiTheme.error)
                .multilineTextAlignment(.center)
                .padding(24)
        } else if model.isEmpty {
            Text("No books yet")
                .font(.subheadline)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
                .padding(24)
        } else {
            let covers = coverURLs
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if model.isStale { offlineNotice }
                    ForEach(settings.shelfOrder) { shelfID in
                        if settings.isShelfVisible(shelfID) {
                            shelf(shelfID, covers: covers)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .refreshable { await model.refresh() }
        }
    }

    private var offlineNotice: some View {
        Label("Offline \u{2014} showing your saved library", systemImage: "wifi.exclamationmark")
            .font(.caption)
            .foregroundStyle(IshiTheme.onSurfaceVariant)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
    }

    @ViewBuilder
    private func shelf(_ id: HomeShelfID, covers: [String: URL]) -> some View {
        switch id {
        case .continueReading:
            if !model.continueReading.isEmpty {
                ContinueReadingCarousel(
                    items: model.continueReading,
                    itemWidth: itemWidth,
                    accent: accent,
                    covers: covers,
                    onSelect: onSelect,
                    onDismiss: { book in Task { await model.dismissFromContinueReading(book) } }
                )
            }
        case .lastSeriesRead:
            if !model.lastSeriesRead.isEmpty {
                ShelfCarousel(
                    title: id.displayName,
                    books: model.lastSeriesRead,
                    itemWidth: itemWidth,
                    focusBookURL: model.lastSeriesReadFocusURL,
                    covers: covers,
                    onSelect: onSelect
                )
            }
        case .recentlyAdded:
            if !model.recentlyAdded.isEmpty {
                ShelfCarousel(
                    title: id.displayName,
                    books: model.recentlyAdded,
                    itemWidth: itemWidth,
                    focusBookURL: nil,
                    covers: covers,
                    onSelect: onSelect
                )
            }
        case .myLibrary:
            if !model.myLibrary.isEmpty {
                ShelfGrid(
                    title: id.displayName,
                    books: model.myLibrary,
                    columns: settings.coverSize.homeGridColumns,
                    covers: covers,
                    onSelect: onSelect
                )
            }
        }
    }
}

// MARK: - Shelf headings

private struct ShelfTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.headline)
            .foregroundStyle(IshiTheme.onSurface)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
    }
}

// MARK: - Carousels

/// A horizontal shelf.
///
/// `focusBookURL` -- used by Last Series Read to point at whichever volume was actually read most
/// recently -- drives an initial scroll so that volume is visible rather than buried off-screen.
/// `ScrollViewReader` is the iOS equivalent of Android's `LazyListState.scrollToItem`, and it
/// centres the target where there is room and clamps at the ends on its own, which is the
/// behaviour the Android version had to arrange by hand.
private struct ShelfCarousel: View {

    @Environment(\.bookAvailability) private var availability
    let title: String
    let books: [Book]
    let itemWidth: CGFloat
    let focusBookURL: String?
    let covers: [String: URL]
    let onSelect: (Book) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShelfTitle(text: title)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(availability.filtered(books)) { book in
                            Button { onSelect(book) } label: {
                                BookCoverCard(
                                    book: book,
                                    coverURL: covers[book.url],
                                    isDimmed: availability.isDimmed(book)
                                )
                                .frame(width: itemWidth)
                            }
                            .buttonStyle(.plain)
                            .id(book.url)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onAppear {
                    // Only scroll when there is something to reveal. Nudging the carousel for the
                    // first volume would leave this shelf looking subtly misaligned against every
                    // other one for no gain.
                    guard let focusBookURL,
                          let index = books.firstIndex(where: { $0.url == focusBookURL }),
                          index > 0
                    else { return }
                    proxy.scrollTo(focusBookURL, anchor: .center)
                }
            }
        }
    }
}

/// Continue Reading's own carousel: each card carries a progress bar and a Remove action, which a
/// plain cover card has nowhere to put.
private struct ContinueReadingCarousel: View {

    @Environment(\.bookAvailability) private var availability

    let items: [ContinueReadingItem]
    let itemWidth: CGFloat
    let accent: Color
    let covers: [String: URL]
    let onSelect: (Book) -> Void
    let onDismiss: (Book) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShelfTitle(text: HomeShelfID.continueReading.displayName)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items.filter { availability.keepsAny([$0.book]) }) { item in
                        ContinueReadingCard(
                            item: item,
                            accent: accent,
                            coverURL: covers[item.book.url],
                            isDimmed: availability.isDimmed(item.book),
                            onSelect: { onSelect(item.book) },
                            onDismiss: { onDismiss(item.book) }
                        )
                        .frame(width: itemWidth)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

private struct ContinueReadingCard: View {
    let item: ContinueReadingItem
    let accent: Color
    let coverURL: URL?
    let isDimmed: Bool
    let onSelect: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: onSelect) {
                // The border is suppressed because this card already states progress, more
                // legibly, in the bar below.
                BookCoverCard(
                    book: item.book,
                    coverURL: coverURL,
                    isDimmed: isDimmed,
                    showProgressBorder: false
                )
            }
            .buttonStyle(.plain)

            // The bar's height is reserved even with no percent yet, so Remove lands in the same
            // place on every card instead of shifting up for books without one.
            ZStack(alignment: .leading) {
                Capsule().fill(IshiTheme.surfaceVariant)
                if let percent = item.percent {
                    GeometryReader { geometry in
                        Capsule()
                            .fill(accent)
                            .frame(width: geometry.size.width * min(1, max(0, percent / 100)))
                    }
                }
            }
            .frame(height: 4)

            Button("Remove", action: onDismiss)
                .font(.caption2)
                .buttonStyle(.plain)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
        }
    }
}

// MARK: - Grid shelf

/// Rows of exactly `columns` cards, each taking an equal share of the width.
///
/// Fixed rows rather than a `LazyVGrid` because this sits inside Home's own vertical scroll view:
/// nesting a second vertically-scrolling container needs a bounded height that is not naturally
/// available here, and an adaptive grid would leave uneven trailing gaps.
private struct ShelfGrid: View {

    @Environment(\.bookAvailability) private var availability
    let title: String
    let books: [Book]
    let columns: Int
    let covers: [String: URL]
    let onSelect: (Book) -> Void

    private var rows: [[Book]] {
        // Filtered before the rows are cut, not after: chunking first and filtering each row
        // would leave gaps where the hidden books were.
        let books = availability.filtered(self.books)
        return stride(from: 0, to: books.count, by: max(1, columns)).map { start in
            Array(books[start..<min(start + max(1, columns), books.count)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShelfTitle(text: title)
            VStack(spacing: 12) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(row) { book in
                            Button { onSelect(book) } label: {
                                BookCoverCard(
                                    book: book,
                                    coverURL: covers[book.url],
                                    isDimmed: availability.isDimmed(book)
                                )
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity)
                        }
                        // Keeps a short last row's cards the same width as every other row's,
                        // rather than stretching two cards across the whole width.
                        if row.count < columns {
                            ForEach(0..<(columns - row.count), id: \.self) { _ in
                                Spacer().frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

#if DEBUG
#Preview("Home") {
    NavigationStack {
        HomeContent(model: .previewPopulated(), settings: AppSettings(), onSelect: { _ in })
    }
}
#endif
