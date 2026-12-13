import Foundation
import Observation

/// Which slice of the library is on screen.
///
/// Ishi-Read's web library has no such toggle: Books, Audiobooks and Manga are separate nav
/// destinations that each mount the same flat grid. Android folds them into one screen with a tab
/// switch, and this follows it -- the filter and sort behaviour matches the website exactly either
/// way. Manga is any book whose `rendition` is "Comic", carved out of Books the same way
/// Audiobooks are.
public enum LibraryTab: String, CaseIterable, Identifiable, Sendable {
    case books
    case audiobooks
    case manga

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .books: return "Books"
        case .audiobooks: return "Audiobooks"
        case .manga: return "Manga"
        }
    }

    var emptyMessage: String {
        switch self {
        case .books: return "No books yet"
        case .audiobooks: return "No audiobooks yet"
        case .manga: return "No manga yet"
        }
    }

    func contains(_ book: Book) -> Bool {
        switch self {
        case .books: return !book.isAudiobook && !book.isComic
        case .audiobooks: return book.isAudiobook
        case .manga: return book.isComic
        }
    }
}

@MainActor
@Observable
public final class LibraryViewModel {

    public private(set) var allBooks: [Book] = []
    public var tab: LibraryTab = .books
    /// Title A-Z, deliberately different from the shelf views' "newest first" default -- that is
    /// what the website does, and a shelf is a reading queue while the library is a reference.
    public var sortMode: SortMode = .titleAsc
    public var searchQuery: String = ""

    public private(set) var isLoading = false
    /// The library on screen came from the cache because the server could not be reached, so
    /// anything not downloaded cannot actually be opened.
    public private(set) var isStale = false
    public private(set) var errorMessage: String?

    private var baseURL: URL?
    private let library: LibraryRepository
    private let api: APIClient

    public init(library: LibraryRepository, api: APIClient) {
        self.library = library
        self.api = api
    }

    // MARK: - Loading

    /// Paints whatever is cached before asking the server, so the grid appears immediately on
    /// launch instead of after a round trip. A spinner is only shown when there is genuinely
    /// nothing to paint yet -- this device's first launch.
    public func load() async {
        baseURL = await api.baseURL

        if allBooks.isEmpty, let cached = try? await library.cachedBooks(), !cached.isEmpty {
            allBooks = cached
        }

        isLoading = allBooks.isEmpty
        errorMessage = nil
        defer { isLoading = false }

        do {
            let fetch = try await library.fetchBooks()
            allBooks = fetch.books
            isStale = fetch.isStale
            errorMessage = nil
        } catch {
            // Only reachable when the cache is empty too; otherwise `fetchBooks` returns the
            // cached library marked stale rather than throwing.
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Couldn't load your library."
        }
    }

    public func refresh() async {
        await load()
    }

    // MARK: - What to show

    public var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The books the grid should render.
    ///
    /// A search deliberately ignores the current tab and looks at the whole library, matching
    /// Android and the website: someone searching for a title does not want to be told it is
    /// missing because they happened to be on the Audiobooks tab.
    public var visibleBooks: [Book] {
        let pool = isSearching ? allBooks.matching(searchQuery) : allBooks.filter(tab.contains)
        return pool.sorted(by: sortMode)
    }

    /// Only shown once a load has finished and found nothing -- an empty grid mid-load would read
    /// as an empty library.
    public var emptyMessage: String? {
        guard !isLoading, visibleBooks.isEmpty, errorMessage == nil else { return nil }
        return isSearching ? "No books match \u{201C}\(searchQuery)\u{201D}" : tab.emptyMessage
    }

    /// Covers are server-relative paths, so they need the configured host prepended.
    public func coverURL(for book: Book) -> URL? {
        guard let baseURL, !book.cover.isEmpty else { return nil }
        let suffix = book.cover.hasPrefix("/") ? String(book.cover.dropFirst()) : book.cover
        return URL(string: baseURL.absoluteString + "/" + suffix)
    }

    /// Every card on the Audiobooks tab is a square cover, so there is no taller neighbour to line
    /// up with and reserving portrait height would just band each row with empty space. Mixed
    /// grids -- search results included -- keep the uniform slot.
    public var usesUniformCoverSlot: Bool {
        isSearching || tab != .audiobooks
    }
}

#if DEBUG
public extension LibraryViewModel {
    /// Parks a model on a fixed set of books for previews and the screenshot harness. Debug-only,
    /// and a factory on the real type so the screenshots render the view that ships.
    static func preview(
        books: [Book],
        tab: LibraryTab = .books,
        sortMode: SortMode = .titleAsc,
        searchQuery: String = "",
        isStale: Bool = false,
        errorMessage: String? = nil
    ) -> LibraryViewModel {
        let database = try! IshiDatabase.inMemory()
        let api = APIClient()
        let model = LibraryViewModel(
            library: LibraryRepository(api: api, database: database),
            api: api
        )
        model.allBooks = books
        model.tab = tab
        model.sortMode = sortMode
        model.searchQuery = searchQuery
        model.isStale = isStale
        model.errorMessage = errorMessage
        return model
    }

    /// A spread wide enough to exercise the grid: portrait and square covers, a long title, a
    /// series, and tags for search to match on.
    nonisolated static var previewBooks: [Book] {
        [
            Book(
                title: "Sample Book 814",
                author: "Sample Author 23",
                cover: "",
                url: "/read/manifest/a",
                addedAt: 300,
                tags: ["fiction", "classics"]
            ),
            Book(
                title: "A Title Long Enough To Need Two Lines On A Narrow Phone",
                author: "Sample Author 4",
                cover: "",
                url: "/read/manifest/b",
                addedAt: 200
            ),
            Book(
                title: "Sample Book 173",
                author: "Sample Author 18",
                narrators: ["Test User 3"],
                cover: "",
                url: "/read/manifest/c",
                rendition: "Audiobook",
                isAudiobook: true,
                addedAt: 400,
                series: BookSeries(name: "Sample Series 6", position: 8),
                duration: 73606
            ),
            Book(
                title: "Sample Book 212",
                author: "Sample Author 26",
                cover: "",
                url: "/read/manifest/d",
                rendition: "Comic",
                addedAt: 100,
                series: BookSeries(name: "Sample Series 16", position: 1)
            ),
            Book(
                title: "Sample Book 395",
                author: "Sample Author 23",
                cover: "",
                url: "/read/manifest/e",
                addedAt: 500
            ),
        ]
    }
}
#endif
