import Foundation
import Observation

/// The create/rename form's state, kept here rather than in the view so a half-filled form
/// survives the sheet being redrawn.
public struct ShelfForm: Hashable, Sendable {
    /// Nil when creating, set when renaming an existing shelf.
    public var editingShelfID: String?
    public var name: String = ""
    public var icon: String = defaultShelfIcon
    /// Set when the form was opened from a book, which is then added to the shelf the moment it
    /// is created -- the same thing the website's shelf form modal does.
    public var addBookURL: String?

    public init(
        editingShelfID: String? = nil,
        name: String = "",
        icon: String = defaultShelfIcon,
        addBookURL: String? = nil
    ) {
        self.editingShelfID = editingShelfID
        self.name = name
        self.icon = icon
        self.addBookURL = addBookURL
    }

    public var isEditing: Bool { editingShelfID != nil }
    public var canSubmit: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Custom shelves.
///
/// Ports the website's `useCustomShelves.ts`: a flat array under library-prefs' `customShelves`
/// key whose own order *is* display order, each shelf holding a list of member book URLs. Every
/// mutation lands in local state immediately and then patches the whole array back, which is
/// what the website does and what `LibraryPrefsRepository.patch` is built for -- so a shelf
/// created offline is kept and pushed later rather than refused.
@MainActor
@Observable
public final class ShelvesViewModel {

    public private(set) var shelves: [CustomShelf] = []
    public private(set) var allBooks: [Book] = []
    public private(set) var isLoading = false
    public private(set) var isStale = false
    public private(set) var errorMessage: String?

    public private(set) var selectedShelfID: String?
    /// The member-picker mode, where tapping a cover adds or removes it instead of opening it.
    public var isManagingBooks = false
    public var form: ShelfForm?
    public var pendingDeleteShelfID: String?

    private var baseURL: URL?
    private let library: LibraryRepository
    private let libraryPrefs: LibraryPrefsRepository
    private let api: APIClient

    public init(library: LibraryRepository, libraryPrefs: LibraryPrefsRepository, api: APIClient) {
        self.library = library
        self.libraryPrefs = libraryPrefs
        self.api = api
    }

    // MARK: - Loading

    public func load() async {
        baseURL = await api.baseURL
        isLoading = shelves.isEmpty
        errorMessage = nil
        defer { isLoading = false }

        shelves = await libraryPrefs.customShelves()

        do {
            let fetch = try await library.fetchBooks()
            allBooks = fetch.books
            isStale = fetch.isStale
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't load your library."
        }
    }

    public func refresh() async { await load() }

    // MARK: - Selection

    public func select(_ shelfID: String) {
        selectedShelfID = shelfID
        isManagingBooks = false
    }

    public func clearSelection() {
        selectedShelfID = nil
        isManagingBooks = false
    }

    public var selectedShelf: CustomShelf? {
        shelves.first { $0.id == selectedShelfID }
    }

    /// The selected shelf's books, resolved against the library.
    ///
    /// A shelf entry whose book is no longer in the library is dropped silently, which is the
    /// website's own join-by-url behaviour: a deleted book must not leave a hole on the shelf,
    /// and it is not this screen's business to announce it. Order is the shelf's own.
    public var selectedShelfBooks: [Book] {
        guard let shelf = selectedShelf else { return [] }
        let byURL = Dictionary(allBooks.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        return shelf.books.compactMap { byURL[$0.url] }
    }

    public var emptyMessage: String? {
        guard !isLoading, errorMessage == nil else { return nil }
        if let shelf = selectedShelf {
            return selectedShelfBooks.isEmpty
                ? "\(shelf.name) is empty. Use Manage Books to add some."
                : nil
        }
        return shelves.isEmpty ? "No shelves yet. Create one to group books however you like." : nil
    }

    // MARK: - The form

    public func openCreateForm(addingBook book: Book? = nil) {
        form = ShelfForm(addBookURL: book?.url)
    }

    public func openRenameForm(_ shelfID: String) {
        guard let shelf = shelves.first(where: { $0.id == shelfID }) else { return }
        form = ShelfForm(editingShelfID: shelfID, name: shelf.name, icon: shelf.icon)
    }

    public func closeForm() { form = nil }

    /// Applies the form. A blank name is simply ignored rather than reported: the submit control
    /// is disabled for it, so reaching here with one is a programming error, not a user error.
    public func submitForm() async {
        guard let form else { return }
        let name = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }

        let updated: [CustomShelf]
        if let editingShelfID = form.editingShelfID {
            updated = shelves.map { shelf in
                shelf.id == editingShelfID
                    ? CustomShelf(id: shelf.id, name: name, icon: form.icon, books: shelf.books)
                    : shelf
            }
        } else {
            let initialBooks = form.addBookURL.map {
                [ShelfBookEntry(url: $0, addedAt: Double(Millis.now()))]
            } ?? []
            updated = shelves + [
                CustomShelf(id: UUID().uuidString, name: name, icon: form.icon, books: initialBooks)
            ]
        }

        shelves = updated
        self.form = nil
        await persist(updated)
    }

    // MARK: - Deleting

    public func requestDelete(_ shelfID: String) { pendingDeleteShelfID = shelfID }
    public func cancelDelete() { pendingDeleteShelfID = nil }

    public func confirmDelete() async {
        guard let shelfID = pendingDeleteShelfID else { return }
        let updated = shelves.filter { $0.id != shelfID }
        shelves = updated
        pendingDeleteShelfID = nil
        if selectedShelfID == shelfID { clearSelection() }
        await persist(updated)
    }

    // MARK: - Membership

    public func isInShelf(_ book: Book, shelfID: String) -> Bool {
        shelves.first { $0.id == shelfID }?.books.contains { $0.url == book.url } ?? false
    }

    /// Toggles a book's membership. Adding appends, so a shelf keeps the order books were put on
    /// it in -- the shelf is a reading queue, not an index.
    public func toggleBookInSelectedShelf(_ book: Book) async {
        guard let shelfID = selectedShelfID else { return }
        await toggle(book, shelfID: shelfID)
    }

    public func toggle(_ book: Book, shelfID: String) async {
        guard shelves.contains(where: { $0.id == shelfID }) else { return }
        let shouldAdd = !isInShelf(book, shelfID: shelfID)

        let updated = shelves.map { shelf -> CustomShelf in
            guard shelf.id == shelfID else { return shelf }
            let without = shelf.books.filter { $0.url != book.url }
            let books = shouldAdd
                ? without + [ShelfBookEntry(url: book.url, addedAt: Double(Millis.now()))]
                : without
            return CustomShelf(id: shelf.id, name: shelf.name, icon: shelf.icon, books: books)
        }

        shelves = updated
        await persist(updated)
    }

    // MARK: - Reordering

    /// Reorders from a drag gesture.
    ///
    /// Safe to persist immediately, unlike on Android: `onMove` reports once per completed move,
    /// whereas Compose's drag handler fires on every swap mid-drag and so had to split the local
    /// reorder from the patch that follows it.
    public func moveShelves(from source: IndexSet, to destination: Int) async {
        var updated = shelves
        updated.move(fromOffsets: source, toOffset: destination)
        guard updated.map(\.id) != shelves.map(\.id) else { return }
        shelves = updated
        await persist(updated)
    }

    /// Moves a shelf one place, for the row's own menu -- the only route to reordering when a
    /// drag is not available, which includes VoiceOver.
    public func moveShelf(_ shelfID: String, by delta: Int) async {
        guard let from = shelves.firstIndex(where: { $0.id == shelfID }) else { return }
        let to = min(max(0, from + delta), shelves.count - 1)
        guard from != to else { return }

        var updated = shelves
        let moved = updated.remove(at: from)
        updated.insert(moved, at: to)
        shelves = updated
        await persist(updated)
    }

    // MARK: - Covers

    public func coverURL(for book: Book) -> URL? {
        guard let baseURL, !book.cover.isEmpty else { return nil }
        let suffix = book.cover.hasPrefix("/") ? String(book.cover.dropFirst()) : book.cover
        return URL(string: baseURL.absoluteString + "/" + suffix)
    }

    /// How many of a shelf's entries actually resolve to a book in the library, which is what the
    /// overview row should count -- not the raw entry count, which can include books since
    /// deleted from the server.
    public func bookCount(of shelf: CustomShelf) -> Int {
        let urls = Set(allBooks.map(\.url))
        return shelf.books.filter { urls.contains($0.url) }.count
    }

    private func persist(_ shelves: [CustomShelf]) async {
        await libraryPrefs.setCustomShelves(shelves)
    }
}

#if DEBUG
public extension ShelvesViewModel {
    static func preview(
        shelves: [CustomShelf] = [],
        books: [Book] = [],
        selectedShelfID: String? = nil,
        isManagingBooks: Bool = false,
        form: ShelfForm? = nil,
        pendingDeleteShelfID: String? = nil,
        isStale: Bool = false,
        errorMessage: String? = nil
    ) -> ShelvesViewModel {
        let database = try! IshiDatabase.inMemory()
        let api = APIClient()
        let model = ShelvesViewModel(
            library: LibraryRepository(api: api, database: database),
            libraryPrefs: LibraryPrefsRepository(api: api, database: database),
            api: api
        )
        model.shelves = shelves
        model.allBooks = books
        model.selectedShelfID = selectedShelfID
        model.isManagingBooks = isManagingBooks
        model.form = form
        model.pendingDeleteShelfID = pendingDeleteShelfID
        model.isStale = isStale
        model.errorMessage = errorMessage
        return model
    }

    nonisolated static var previewShelves: [CustomShelf] {
        let books = LibraryViewModel.previewBooks
        return [
            CustomShelf(
                id: "shelf-1",
                name: "Reading Next",
                icon: "\u{1F4DA}",
                books: books.prefix(3).map { ShelfBookEntry(url: $0.url, addedAt: 1) }
            ),
            CustomShelf(
                id: "shelf-2",
                name: "Favourites",
                icon: "\u{2B50}",
                books: [ShelfBookEntry(url: books[4].url, addedAt: 2)]
            ),
            CustomShelf(id: "shelf-3", name: "Someday", icon: "\u{1F550}", books: []),
            CustomShelf(
                id: "shelf-4",
                name: "A Shelf With A Name Long Enough To Wrap",
                icon: "\u{1F9EA}",
                books: books.map { ShelfBookEntry(url: $0.url, addedAt: 3) }
            ),
        ]
    }
}
#endif
