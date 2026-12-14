import SwiftUI

/// The library grid: a tab per media kind, a sort menu, search, and pull to refresh.
public struct LibraryScreen: View {

    @State private var model: LibraryViewModel
    private let coverSize: CoverSize
    private let onSelect: (Book) -> Void

    public init(
        model: LibraryViewModel,
        coverSize: CoverSize = .medium,
        onSelect: @escaping (Book) -> Void
    ) {
        self._model = State(initialValue: model)
        self.coverSize = coverSize
        self.onSelect = onSelect
    }

    public var body: some View {
        LibraryContent(model: model, coverSize: coverSize, onSelect: onSelect)
            .task { await model.load() }
    }
}

/// The rendering, with no loading of its own, so the screenshot harness can capture each state --
/// `ImageRenderer` does not run `.task`.
struct LibraryContent: View {

    /// Whether each book is on this device, and whether that matters right now. From the
    /// environment, because the answer is one directory listing shared by every grid.
    @Environment(\.bookAvailability) private var availability

    @Bindable var model: LibraryViewModel
    let coverSize: CoverSize
    let onSelect: (Book) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Hidden while searching: results span the whole library on purpose, so a tab strip
            // alongside them would imply a filter that is not being applied.
            if !model.isSearching {
                tabStrip
            }

            if model.isStale {
                offlineNotice
            }

            grid
        }
        .background(IshiTheme.background)
        .navigationTitle(model.isSearching ? "Search" : "Library")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { sortMenu }
        .searchable(
            text: $model.searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Title, author, series or tag"
        )
    }

    // MARK: - Chrome

    private var tabStrip: some View {
        Picker("Library section", selection: $model.tab) {
            ForEach(LibraryTab.allCases) { tab in
                Text(tab.title).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var offlineNotice: some View {
        Label("Offline \u{2014} showing your saved library", systemImage: "wifi.exclamationmark")
            .font(.caption)
            .foregroundStyle(IshiTheme.onSurfaceVariant)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
    }

    @ToolbarContentBuilder
    private var sortMenu: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                // A Picker inside a Menu renders as a checked list, which is what the sort
                // control wants: six mutually exclusive options with the current one marked.
                Picker("Sort", selection: $model.sortMode) {
                    ForEach(SortMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
        }
    }

    // MARK: - Grid

    @ViewBuilder
    private var grid: some View {
        if model.isLoading && model.visibleBooks.isEmpty {
            centred { ProgressView().controlSize(.large) }
        } else if let errorMessage = model.errorMessage, model.visibleBooks.isEmpty {
            centred {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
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
        } else {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: coverSize.minWidth), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(availability.filtered(model.visibleBooks)) { book in
                        Button {
                            onSelect(book)
                        } label: {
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

#if DEBUG
#Preview("Library") {
    NavigationStack {
        LibraryContent(
            model: .preview(books: LibraryViewModel.previewBooks),
            coverSize: .medium,
            onSelect: { _ in }
        )
    }
}
#endif
