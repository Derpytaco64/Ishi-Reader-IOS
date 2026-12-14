import SwiftUI

/// Shelves: an overview list, drilling into one shelf's books, with a member picker.
public struct ShelvesScreen: View {

    @State private var model: ShelvesViewModel
    private let coverSize: CoverSize
    private let onSelect: (Book) -> Void

    public init(
        model: ShelvesViewModel,
        coverSize: CoverSize = .medium,
        onSelect: @escaping (Book) -> Void
    ) {
        self._model = State(initialValue: model)
        self.coverSize = coverSize
        self.onSelect = onSelect
    }

    public var body: some View {
        ShelvesContent(model: model, coverSize: coverSize, onSelect: onSelect)
            .task { await model.load() }
    }
}

/// The rendering, with no loading of its own, so the screenshot harness can capture each state.
struct ShelvesContent: View {

    /// Whether each book is on this device, and whether that matters right now. From the
    /// environment, because the answer is one directory listing shared by every grid.
    @Environment(\.bookAvailability) private var availability

    @Bindable var model: ShelvesViewModel
    let coverSize: CoverSize
    let onSelect: (Book) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if model.isStale { offlineNotice }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(IshiTheme.background)
        .navigationTitle(model.selectedShelf?.name ?? "Shelves")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .sheet(isPresented: Binding(get: { model.form != nil }, set: { if !$0 { model.closeForm() } })) {
            if model.form != nil {
                ShelfFormSheet(model: model)
            }
        }
        .alert(
            "Delete this shelf?",
            isPresented: Binding(
                get: { model.pendingDeleteShelfID != nil },
                set: { if !$0 { model.cancelDelete() } }
            )
        ) {
            Button("Delete", role: .destructive) { Task { await model.confirmDelete() } }
            Button("Cancel", role: .cancel) { model.cancelDelete() }
        } message: {
            Text("The shelf is removed for every device. The books on it are not affected.")
        }
    }

    // MARK: - Chrome

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if model.selectedShelf != nil {
            ToolbarItem(placement: .topBarLeading) {
                Button { model.clearSelection() } label: {
                    Label("All shelves", systemImage: "chevron.left")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.isManagingBooks.toggle()
                } label: {
                    Label(
                        model.isManagingBooks ? "Done" : "Manage Books",
                        systemImage: model.isManagingBooks ? "checkmark" : "plus.square.on.square"
                    )
                }
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button { model.openCreateForm() } label: {
                    Label("New shelf", systemImage: "plus")
                }
            }
        }
    }

    private var offlineNotice: some View {
        Label("Offline \u{2014} showing your saved library", systemImage: "wifi.exclamationmark")
            .font(.caption)
            .foregroundStyle(IshiTheme.onSurfaceVariant)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading && model.shelves.isEmpty {
            centred { ProgressView().controlSize(.large) }
        } else if let errorMessage = model.errorMessage, model.shelves.isEmpty {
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
        } else if model.selectedShelf != nil {
            shelfBooks
        } else {
            overview
        }
    }

    // MARK: - Overview

    private var overview: some View {
        List {
            ForEach(Array(model.shelves.enumerated()), id: \.element.id) { index, shelf in
                Button { model.select(shelf.id) } label: {
                    ShelfRow(shelf: shelf, bookCount: model.bookCount(of: shelf))
                }
                .buttonStyle(.plain)
                // Rename and delete live in a swipe action rather than on the row: the row's
                // whole job is to open the shelf, and two more tap targets on it would make that
                // a game of aim.
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { model.requestDelete(shelf.id) } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    Button { model.openRenameForm(shelf.id) } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    .tint(IshiTheme.onSurfaceVariant)
                }
                .swipeActions(edge: .leading) {
                    Button { Task { await model.moveShelf(shelf.id, by: -1) } } label: {
                        Label("Move up", systemImage: "arrow.up")
                    }
                    .disabled(index == 0)
                    Button { Task { await model.moveShelf(shelf.id, by: 1) } } label: {
                        Label("Move down", systemImage: "arrow.down")
                    }
                    .disabled(index == model.shelves.count - 1)
                }
            }

            if let emptyMessage = model.emptyMessage {
                Text(emptyMessage)
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await model.refresh() }
    }

    // MARK: - One shelf

    @ViewBuilder
    private var shelfBooks: some View {
        // In manage mode the grid is the whole library with the shelf's members ticked, so adding
        // and removing are the same gesture in one place.
        let books = model.isManagingBooks ? model.allBooks : model.selectedShelfBooks

        if books.isEmpty, let emptyMessage = model.emptyMessage {
            centred {
                Text(emptyMessage)
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(32)
            }
        } else {
            ScrollView {
                if model.isManagingBooks {
                    Text("Tap a cover to add it to or remove it from this shelf.")
                        .font(.caption)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: coverSize.minWidth), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(availability.filtered(books)) { book in
                        Button {
                            if model.isManagingBooks {
                                Task { await model.toggleBookInSelectedShelf(book) }
                            } else {
                                onSelect(book)
                            }
                        } label: {
                            BookCoverCard(
                                book: book,
                                coverURL: model.coverURL(for: book),
                                isDimmed: availability.isDimmed(book),
                                isSelected: model.isManagingBooks
                                    && model.selectedShelfID.map { model.isInShelf(book, shelfID: $0) } == true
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

/// One shelf in the overview: its emoji, its name, and how many books are actually on it.
private struct ShelfRow: View {
    let shelf: CustomShelf
    let bookCount: Int

    var body: some View {
        HStack(spacing: 12) {
            Text(shelf.icon)
                .font(.title2)
                // Fixed width so every name starts at the same x, whatever the emoji's own
                // advance width is -- they vary more than you would expect.
                .frame(width: 34, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.name)
                    .font(.body)
                    .foregroundStyle(IshiTheme.onSurface)
                Text(bookCount == 1 ? "1 book" : "\(bookCount) books")
                    .font(.caption)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

#if DEBUG
#Preview("Shelves") {
    NavigationStack {
        ShelvesContent(
            model: .preview(shelves: ShelvesViewModel.previewShelves, books: LibraryViewModel.previewBooks),
            coverSize: .medium,
            onSelect: { _ in }
        )
    }
}
#endif
