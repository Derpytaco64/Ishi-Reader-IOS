import Foundation
import Observation

/// One card on the Continue Reading shelf: the book, plus how far through it the reader is.
public struct ContinueReadingItem: Identifiable, Hashable, Sendable {
    public let book: Book
    public let percent: Double?

    public var id: String { book.url }

    public init(book: Book, percent: Double?) {
        self.book = book
        self.percent = percent
    }
}

/// Home's four shelves.
///
/// Reimplements the derived shelves from Ishi-Read's `src/app/page.tsx`, which computes all of
/// this client-side over the same `/api/books` response rather than offering an aggregation
/// endpoint. So the arithmetic below *is* the feature, and it has to agree with the website's:
///
/// - **Continue Reading** -- books with a last-read time, not finished (percent < 100), not
///   dismissed (or read again since being dismissed), newest first, capped at 5.
/// - **Last Series Read** -- every book in whichever series contains the single most recently
///   read book across the whole library, ordered by series position.
/// - **Recently Added** -- newest `addedAt` first, capped at 20.
/// - **My Library** -- everything, alphabetical by title.
///
/// Which shelves are shown, and in what order, is the screen's business (and the user's stored
/// preference), not this type's.
@MainActor
@Observable
public final class HomeViewModel {

    public private(set) var isLoading = false
    public private(set) var errorMessage: String?
    /// The books on screen came from the cache because the server could not be reached.
    public private(set) var isStale = false

    public private(set) var continueReading: [ContinueReadingItem] = []
    public private(set) var lastSeriesRead: [Book] = []
    /// Which of `lastSeriesRead` was the volume that made this the most recently read series --
    /// the one the carousel should scroll to reveal. Nil exactly when `lastSeriesRead` is empty.
    public private(set) var lastSeriesReadFocusURL: String?
    public private(set) var recentlyAdded: [Book] = []
    public private(set) var myLibrary: [Book] = []

    private var baseURL: URL?
    private let library: LibraryRepository
    private let positions: PositionRepository
    private let libraryPrefs: LibraryPrefsRepository
    private let api: APIClient

    public init(
        library: LibraryRepository,
        positions: PositionRepository,
        libraryPrefs: LibraryPrefsRepository,
        api: APIClient
    ) {
        self.library = library
        self.positions = positions
        self.libraryPrefs = libraryPrefs
        self.api = api
    }

    /// True when every shelf is empty, which is what the loading and error states are gated on.
    /// Distinct from "a shelf the user has hidden is empty".
    public var isEmpty: Bool {
        continueReading.isEmpty && lastSeriesRead.isEmpty && recentlyAdded.isEmpty && myLibrary.isEmpty
    }

    // MARK: - Loading

    public func refresh() async {
        baseURL = await api.baseURL
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        // Paint whatever is already cached before waiting on the server, so a returning user's
        // shelves appear immediately instead of behind a spinner while a slow or unreachable
        // connection is still being established. Skipped on a genuinely empty cache -- this
        // device's first launch -- which keeps the loading state meaningful there.
        if let cached = try? await library.cachedBooks(), !cached.isEmpty {
            await buildShelves(from: cached)
        }

        do {
            let fetch = try await library.fetchBooks()
            await buildShelves(from: fetch.books)
            isStale = fetch.isStale
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't load your library."
        }
    }

    /// Takes a book off Continue Reading until it is read past this point again.
    public func dismissFromContinueReading(_ book: Book) async {
        continueReading.removeAll { $0.book.url == book.url }

        // `book.lastReadAt` alone is not enough: a book only ever read offline has no server
        // timestamp yet and can still be on the shelf (see `effectiveLastReadAt`), so without
        // the local table this would silently do nothing beyond the optimistic removal above.
        let localTimestamps = await positions.localLastReadTimestamps()
        guard let lastReadAt = Self.effectiveLastReadAt(book, localTimestamps) else { return }

        var dismissed = await libraryPrefs.continueReadingDismissed()
        dismissed[book.url] = lastReadAt
        await libraryPrefs.setContinueReadingDismissed(dismissed)
    }

    // MARK: - Shelves

    private func buildShelves(from allBooks: [Book]) async {
        let dismissed = await libraryPrefs.continueReadingDismissed()
        let localTimestamps = await positions.localLastReadTimestamps()

        let (seriesBooks, focusURL) = Self.lastSeriesRead(in: allBooks, localTimestamps: localTimestamps)

        continueReading = await computeContinueReading(
            allBooks,
            dismissed: dismissed,
            localTimestamps: localTimestamps
        )
        lastSeriesRead = seriesBooks
        lastSeriesReadFocusURL = focusURL
        recentlyAdded = Array(allBooks.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }.prefix(20))
        myLibrary = allBooks.sorted(by: .titleAsc)
    }

    /// The later of the server's `lastReadAt` and this device's own saved position time, or nil
    /// if the book has never been read anywhere.
    static func effectiveLastReadAt(_ book: Book, _ localTimestamps: [String: Int64]) -> Double? {
        let local = localTimestamps[book.manifestURL].map(Double.init) ?? 0
        let best = max(book.lastReadAt ?? 0, local)
        return best > 0 ? best : nil
    }

    /// A book that has been read somewhere, with the time it was read.
    private struct Candidate: Sendable {
        let book: Book
        let lastReadAt: Double
    }

    /// A candidate with its progress resolved. Named types rather than tuples because both cross
    /// a concurrent task group, where `Sendable` has to be stated.
    private struct Measured: Sendable {
        let book: Book
        let lastReadAt: Double
        let percent: Double?
    }

    private func computeContinueReading(
        _ allBooks: [Book],
        dismissed: [String: Double],
        localTimestamps: [String: Int64]
    ) async -> [ContinueReadingItem] {
        let candidates = allBooks.compactMap { book -> Candidate? in
            Self.effectiveLastReadAt(book, localTimestamps)
                .map { Candidate(book: book, lastReadAt: $0) }
        }
        guard !candidates.isEmpty else { return [] }

        let positions = self.positions
        // The server check inside `position` is what makes a position set on the website or
        // another device show up here at all, since nothing on this device has written one.
        // Bounded fan-out: see `mapConcurrently`.
        let measured = await mapConcurrently(candidates, limit: 8) { candidate -> Measured in
            let manifestURL = candidate.book.manifestURL
            let locator = await positions.position(manifestURL: manifestURL)
            // Prefers the page-accurate cache over the locator's coarser figure, the same
            // preference the cover's progress border and the detail screen use, so Continue
            // Reading's bar never disagrees with either.
            let percent = await positions.localPercent(manifestURL: manifestURL)
                ?? percentFromLocator(locator)
            return Measured(book: candidate.book, lastReadAt: candidate.lastReadAt, percent: percent)
        }

        return measured
            .filter { measurement in
                let notFinished = (measurement.percent ?? 0) < 100
                let dismissedAt = dismissed[measurement.book.url]
                let notDismissed = dismissedAt == nil || dismissedAt! < measurement.lastReadAt
                return notFinished && notDismissed
            }
            .sorted { $0.lastReadAt > $1.lastReadAt }
            .prefix(5)
            .map { ContinueReadingItem(book: $0.book, percent: $0.percent) }
    }

    /// The series' books ordered by series position, alongside the url of whichever one was
    /// actually read most recently -- the "current" volume the carousel should reveal.
    ///
    /// Grouped by name *and* media kind, because an audiobook edition of a series is a separate
    /// shelf from the ebook one everywhere else in the app.
    static func lastSeriesRead(
        in allBooks: [Book],
        localTimestamps: [String: Int64]
    ) -> ([Book], String?) {
        var groups: [String: [Book]] = [:]
        for book in allBooks where book.series != nil {
            groups["\(book.series!.name)|\(book.isAudiobook)", default: []].append(book)
        }

        var best: (key: String, focusURL: String, lastReadAt: Double)?
        for (key, books) in groups {
            let mostRecent = books
                .compactMap { book in effectiveLastReadAt(book, localTimestamps).map { (book, $0) } }
                .max { $0.1 < $1.1 }
            guard let mostRecent else { continue }
            if best == nil || mostRecent.1 > best!.lastReadAt {
                best = (key, mostRecent.0.url, mostRecent.1)
            }
        }

        guard let best else { return ([], nil) }
        let ordered = groups[best.key]!.sorted { ($0.series?.position ?? 0) < ($1.series?.position ?? 0) }
        return (ordered, best.focusURL)
    }

    // MARK: - Covers

    public func coverURL(for book: Book) -> URL? {
        guard let baseURL, !book.cover.isEmpty else { return nil }
        let suffix = book.cover.hasPrefix("/") ? String(book.cover.dropFirst()) : book.cover
        return URL(string: baseURL.absoluteString + "/" + suffix)
    }
}

#if DEBUG
public extension HomeViewModel {
    /// Parks a model on fixed shelves for previews and the screenshot harness.
    static func preview(
        continueReading: [ContinueReadingItem] = [],
        lastSeriesRead: [Book] = [],
        lastSeriesReadFocusURL: String? = nil,
        recentlyAdded: [Book] = [],
        myLibrary: [Book] = [],
        isLoading: Bool = false,
        isStale: Bool = false,
        errorMessage: String? = nil
    ) -> HomeViewModel {
        let database = try! IshiDatabase.inMemory()
        let api = APIClient()
        let model = HomeViewModel(
            library: LibraryRepository(api: api, database: database),
            positions: PositionRepository(api: api, database: database),
            libraryPrefs: LibraryPrefsRepository(api: api, database: database),
            api: api
        )
        model.continueReading = continueReading
        model.lastSeriesRead = lastSeriesRead
        model.lastSeriesReadFocusURL = lastSeriesReadFocusURL
        model.recentlyAdded = recentlyAdded
        model.myLibrary = myLibrary
        model.isLoading = isLoading
        model.isStale = isStale
        model.errorMessage = errorMessage
        return model
    }

    /// A model with all four shelves populated from `LibraryViewModel.previewBooks`.
    static func previewPopulated() -> HomeViewModel {
        let books = LibraryViewModel.previewBooks
        return preview(
            continueReading: [
                ContinueReadingItem(book: books[0], percent: 42.5),
                ContinueReadingItem(book: books[1], percent: nil),
                ContinueReadingItem(book: books[2], percent: 99.9),
            ],
            lastSeriesRead: [books[3], books[2]],
            lastSeriesReadFocusURL: books[2].url,
            recentlyAdded: books.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) },
            myLibrary: books.sorted(by: .titleAsc)
        )
    }
}
#endif
