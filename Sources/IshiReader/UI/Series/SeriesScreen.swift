import SwiftUI

/// Series: a grid of fanned-cover cards, drilling down into one series' volumes.
public struct SeriesScreen: View {

    @State private var model: SeriesViewModel
    private let coverSize: CoverSize
    private let onSelect: (Book) -> Void

    public init(
        model: SeriesViewModel,
        coverSize: CoverSize = .medium,
        onSelect: @escaping (Book) -> Void
    ) {
        self._model = State(initialValue: model)
        self.coverSize = coverSize
        self.onSelect = onSelect
    }

    public var body: some View {
        SeriesContent(model: model, coverSize: coverSize, onSelect: onSelect)
            .task { await model.load() }
    }
}

/// Mirrors the website's fan sizing ratios, which are expressed relative to a 110pt reference
/// cover, scaled down to a width that actually yields more than one column on a phone -- the
/// site's own reference cover gives a single very wide column at mobile widths.
private enum Fan {
    static let coverWidth: CGFloat = 72
    static let height: CGFloat = coverWidth * (210.0 / 110.0)
    static let offset: CGFloat = coverWidth * (40.0 / 110.0)
    static let rotation: Double = 20

    /// A portrait ebook cover, the taller of the two shapes. An audiobook's is square and always
    /// sits inside this.
    private static let coverHeight: CGFloat = coverWidth * 3 / 2
    private static let radians: CGFloat = CGFloat(rotation) * .pi / 180

    /// How far a side cover actually reaches from the middle of the stack: half the width of its
    /// rotated bounding box, plus the distance it is pushed out by.
    private static let reach: CGFloat =
        offset + (coverWidth * cos(radians) + coverHeight * sin(radians)) / 2

    /// Derived from that reach rather than from the website's own 200/110 column ratio, which is
    /// sized for a mouse-width grid: at phone widths it leaves each fan overlapping the one
    /// beside it, and two neighbouring series read as a single pile of six covers.
    static let columnWidth: CGFloat = 2 * reach + 8
}

/// The rendering, with no loading of its own, so the screenshot harness can capture each state.
struct SeriesContent: View {

    /// Whether each book is on this device, and whether that matters right now. From the
    /// environment, because the answer is one directory listing shared by every grid.
    @Environment(\.bookAvailability) private var availability

    @Bindable var model: SeriesViewModel
    let coverSize: CoverSize
    let onSelect: (Book) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // One centred control, which is the sort direction inside a series and the format
            // filter outside one -- never both, since the two are never both meaningful.
            picker
                .padding(.vertical, 4)

            if model.isStale { offlineNotice }

            content(for: model.selectedSlot)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(IshiTheme.background)
        .navigationTitle(model.selectedSlot?.title ?? "Series")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.selectedSlot != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        model.clearSelection()
                    } label: {
                        Label("All series", systemImage: "chevron.left")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var picker: some View {
        if model.selectedSlot != nil {
            Picker("Order", selection: $model.sortDirection) {
                ForEach(SeriesSortDirection.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
        } else {
            Picker("Format", selection: $model.formatFilter) {
                ForEach(SeriesFormatFilter.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
        }
    }

    private var offlineNotice: some View {
        Label("Offline \u{2014} showing your saved library", systemImage: "wifi.exclamationmark")
            .font(.caption)
            .foregroundStyle(IshiTheme.onSurfaceVariant)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
    }

    @ViewBuilder
    private func content(for slot: SeriesSlot?) -> some View {
        if model.isLoading && model.slots.isEmpty {
            centred { ProgressView().controlSize(.large) }
        } else if let errorMessage = model.errorMessage, model.slots.isEmpty {
            centred {
                VStack(spacing: 12) {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                    Button("Try Again") { Task { await model.refresh() } }
                        .font(.subheadline)
                }
                .padding(32)
            }
        } else if let emptyMessage = model.emptyMessage {
            centred {
                Text(emptyMessage)
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(32)
            }
        } else if let slot {
            volumes(of: slot)
        } else {
            overview
        }
    }

    private var overview: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: Fan.columnWidth), spacing: 8)],
                spacing: 16
            ) {
                // A series with *any* volume downloaded stays: its own grid then filters down to
                // those volumes, so a part-downloaded series is still reachable. Only one with
                // nothing on the device disappears.
                ForEach(model.slots.filter { availability.keepsAny($0.books) }) { slot in
                    Button { model.select(slot.key) } label: {
                        SeriesFanCard(
                            slot: slot,
                            centerURL: model.coverURL(for: slot.center),
                            leftURL: slot.left.flatMap { model.coverURL(for: $0) },
                            rightURL: slot.right.flatMap { model.coverURL(for: $0) }
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .refreshable { await model.refresh() }
    }

    private func volumes(of slot: SeriesSlot) -> some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: coverSize.minWidth), spacing: 12)],
                spacing: 12
            ) {
                ForEach(availability.filtered(model.selectedBooks)) { book in
                    Button { onSelect(book) } label: {
                        BookCoverCard(
                            book: book,
                            coverURL: model.coverURL(for: book),
                            isDimmed: availability.isDimmed(book),
                            uniformCoverSlot: model.usesUniformCoverSlot
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .refreshable { await model.refresh() }
    }

    private func centred<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack {
            Spacer()
            content()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// Three covers fanned out behind the series name: the first volume centred, the next two angled
/// away left and right. The whole point is that a series reads as one object in the grid, so the
/// side covers are decoration -- they carry no label and are not separately tappable.
private struct SeriesFanCard: View {
    let slot: SeriesSlot
    let centerURL: URL?
    let leftURL: URL?
    let rightURL: URL?

    private var coverAspect: CGFloat { slot.isAudiobook ? 1 : 2.0 / 3.0 }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let left = slot.left {
                    cover(left, url: leftURL)
                        .rotationEffect(.degrees(-Fan.rotation))
                        .offset(x: -Fan.offset, y: -4)
                }
                if let right = slot.right {
                    cover(right, url: rightURL)
                        .rotationEffect(.degrees(Fan.rotation))
                        .offset(x: Fan.offset, y: -4)
                }
                cover(slot.center, url: centerURL)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Fan.height)

            // Under the stack rather than over the middle cover. The website slides this title up
            // on hover, which is no behaviour at all on a touch screen, so it has to be visible
            // the whole time -- and a permanent panel across the artwork, clipped to one cover's
            // width, was both uglier and more likely to truncate than the space beneath.
            Text(slot.title)
                .font(.caption)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: .infinity)
        }
    }

    private func cover(_ book: Book, url: URL?) -> some View {
        CoverImage(url: url, title: book.title, isAudiobook: book.isAudiobook)
            .frame(width: Fan.coverWidth)
            .aspectRatio(coverAspect, contentMode: .fit)
    }
}

#if DEBUG
#Preview("Series overview") {
    NavigationStack {
        SeriesContent(
            model: .preview(books: SeriesViewModel.previewBooks),
            coverSize: .medium,
            onSelect: { _ in }
        )
    }
}
#endif
