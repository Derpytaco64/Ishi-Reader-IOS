import Foundation
import Observation

/// The same name can exist as both an ebook series and an audiobook series, so the key has to
/// carry the format -- otherwise the two merge into one shelf. Matches `seriesKey()` in the
/// website's `StatefulSeriesView.tsx` exactly, string for string, because this key is also what
/// library-prefs' `anilistLinks` is stored under.
public func seriesKey(name: String, isAudiobook: Bool) -> String {
    "\(name)::\(isAudiobook ? "audiobook" : "ebook")"
}

/// One series in the overview grid.
///
/// `center`, `left` and `right` are the three covers the fan card draws. They are the first three
/// volumes by position, not a random sample: a reader recognises a series by its first cover.
public struct SeriesSlot: Identifiable, Hashable, Sendable {
    public let key: String
    public let name: String
    public let isAudiobook: Bool
    public let books: [Book]
    public let center: Book
    public let left: Book?
    public let right: Book?

    public var id: String { key }

    /// The heading, which has to disambiguate the two editions of one series.
    public var title: String { name + (isAudiobook ? " (Audiobook)" : "") }
}

public enum SeriesSortDirection: String, CaseIterable, Identifiable, Sendable {
    case firstToLast
    case lastToFirst

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .firstToLast: return "Series Order (First \u{2192} Last)"
        case .lastToFirst: return "Series Order (Last \u{2192} First)"
        }
    }
}

/// Which formats appear in the overview grid. Mirrors the library's Books/Audiobooks/Manga split
/// plus an "All" option, which exists here and not there because a series grid mixing formats is
/// meaningful in a way a mixed library grid is not.
public enum SeriesFormatFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case books
    case audiobooks
    case manga

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "All"
        case .books: return "Books"
        case .audiobooks: return "Audiobooks"
        case .manga: return "Manga"
        }
    }

    func contains(_ book: Book) -> Bool {
        switch self {
        case .all: return true
        case .books: return !book.isAudiobook && !book.isComic
        case .audiobooks: return book.isAudiobook
        case .manga: return book.isComic
        }
    }
}

/// Ports the website's `StatefulSeriesView.tsx`: an overview grid of one slot per
/// (series name, format) pair, drilling down into that series' volumes ordered by position.
@MainActor
@Observable
public final class SeriesViewModel {

    public private(set) var isLoading = false
    public private(set) var isStale = false
    public private(set) var errorMessage: String?
    public private(set) var slots: [SeriesSlot] = []

    public private(set) var selectedSeriesKey: String?
    public var sortDirection: SeriesSortDirection = .firstToLast
    public var formatFilter: SeriesFormatFilter = .all {
        didSet { rebuildSlots() }
    }

    private var allBooks: [Book] = []
    private var baseURL: URL?
    private let library: LibraryRepository
    private let api: APIClient

    public init(library: LibraryRepository, api: APIClient) {
        self.library = library
        self.api = api
    }

    // MARK: - Loading

    public func load() async {
        baseURL = await api.baseURL
        isLoading = slots.isEmpty
        errorMessage = nil
        defer { isLoading = false }

        // The same local-first paint Home and the library do: show the cached grid immediately
        // rather than blocking on a server check.
        if allBooks.isEmpty, let cached = try? await library.cachedBooks(), !cached.isEmpty {
            allBooks = cached
            rebuildSlots()
        }

        do {
            let fetch = try await library.fetchBooks()
            allBooks = fetch.books
            isStale = fetch.isStale
            errorMessage = nil
            rebuildSlots()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't load your library."
        }
    }

    public func refresh() async { await load() }

    // MARK: - Selection

    public func select(_ key: String) { selectedSeriesKey = key }
    public func clearSelection() { selectedSeriesKey = nil }

    /// Jumps straight to a book's series, which is how the detail screen's series link and Home's
    /// Last Series Read shelf get here.
    public func select(seriesOf book: Book) {
        guard let series = book.series else { return }
        select(seriesKey(name: series.name, isAudiobook: book.isAudiobook))
    }

    public var selectedSlot: SeriesSlot? {
        slots.first { $0.key == selectedSeriesKey }
    }

    /// The selected series' volumes in the chosen direction.
    public var selectedBooks: [Book] {
        guard let slot = selectedSlot else { return [] }
        let ordered = slot.books.sorted { ($0.series?.position ?? 0) < ($1.series?.position ?? 0) }
        return sortDirection == .lastToFirst ? ordered.reversed() : ordered
    }

    /// Every book in a selected series shares one format -- the key embeds it -- so this grid is
    /// never mixed. An audiobook series therefore gets the square-cell treatment the library's
    /// dedicated Audiobooks tab uses, rather than letterboxing every cover into a portrait slot.
    public var usesUniformCoverSlot: Bool {
        selectedSlot?.isAudiobook != true
    }

    public var emptyMessage: String? {
        guard !isLoading, slots.isEmpty, errorMessage == nil else { return nil }
        return formatFilter == .all
            ? "None of your books have series information yet."
            : "None of your \(formatFilter.label.lowercased()) have series information yet."
    }

    // MARK: - Slots

    private func rebuildSlots() {
        slots = Self.slots(from: allBooks.filter(formatFilter.contains))

        // A selection whose series no longer exists -- the filter changed under it, or the series
        // disappeared from the library -- falls back to the overview rather than showing an empty
        // drill-down with a back button as the only way out.
        if let selectedSeriesKey, !slots.contains(where: { $0.key == selectedSeriesKey }) {
            self.selectedSeriesKey = nil
        }
    }

    static func slots(from books: [Book]) -> [SeriesSlot] {
        var groups: [String: [Book]] = [:]
        for book in books {
            guard let series = book.series else { continue }
            groups[seriesKey(name: series.name, isAudiobook: book.isAudiobook), default: []].append(book)
        }

        return groups.compactMap { key, seriesBooks -> SeriesSlot? in
            // A volume with no position sorts last rather than first, so an unnumbered extra does
            // not become the cover the whole series is recognised by. Ties break on title, so the
            // fan is stable across reloads.
            let ordered = seriesBooks.sorted { lhs, rhs in
                let left = lhs.series?.position ?? .greatestFiniteMagnitude
                let right = rhs.series?.position ?? .greatestFiniteMagnitude
                if left != right { return left < right }
                return lhs.title.localizedCompare(rhs.title) == .orderedAscending
            }
            guard let center = ordered.first, let series = center.series else { return nil }
            let rest = Array(ordered.dropFirst())
            return SeriesSlot(
                key: key,
                name: series.name,
                isAudiobook: center.isAudiobook,
                books: seriesBooks,
                center: center,
                left: rest.count > 0 ? rest[0] : nil,
                right: rest.count > 1 ? rest[1] : nil
            )
        }
        .sorted { lhs, rhs in
            let byName = lhs.name.localizedCompare(rhs.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            // A series held in both editions produces two slots with the same name, and these
            // come out of a dictionary whose iteration order is seeded per process -- so without
            // a tie-break the two swap places between launches, and the grid a reader learned
            // the shape of is laid out differently the next time they open it. The ebook leads,
            // as the edition the series is named after everywhere else.
            if lhs.isAudiobook != rhs.isAudiobook { return !lhs.isAudiobook }
            return lhs.key < rhs.key
        }
    }

    // MARK: - Covers

    public func coverURL(for book: Book) -> URL? {
        guard let baseURL, !book.cover.isEmpty else { return nil }
        let suffix = book.cover.hasPrefix("/") ? String(book.cover.dropFirst()) : book.cover
        return URL(string: baseURL.absoluteString + "/" + suffix)
    }
}

#if DEBUG
public extension SeriesViewModel {
    static func preview(
        books: [Book],
        selectedSeriesKey: String? = nil,
        sortDirection: SeriesSortDirection = .firstToLast,
        formatFilter: SeriesFormatFilter = .all,
        isStale: Bool = false,
        errorMessage: String? = nil
    ) -> SeriesViewModel {
        let database = try! IshiDatabase.inMemory()
        let api = APIClient()
        let model = SeriesViewModel(library: LibraryRepository(api: api, database: database), api: api)
        model.allBooks = books
        model.formatFilter = formatFilter
        model.sortDirection = sortDirection
        model.rebuildSlots()
        model.selectedSeriesKey = selectedSeriesKey
        model.isStale = isStale
        model.errorMessage = errorMessage
        return model
    }

    /// Three series' worth of volumes: one long ebook series, a short one, and an audiobook
    /// series sharing a name with the ebook one so the format split is visible.
    nonisolated static var previewBooks: [Book] {
        func volume(_ series: String, _ position: Double, audiobook: Bool = false, comic: Bool = false) -> Book {
            Book(
                title: "\(series) \(Int(position))",
                author: "Sample Author \(Int(position))",
                cover: "",
                url: "/read/manifest/\(series)-\(Int(position))-\(audiobook ? "a" : "e")",
                rendition: comic ? "Comic" : (audiobook ? "Audiobook" : nil),
                isAudiobook: audiobook,
                series: BookSeries(name: series, position: position)
            )
        }
        return [
            volume("Sample Series 6", 1), volume("Sample Series 6", 2), volume("Sample Series 6", 3),
            volume("Sample Series 6", 4), volume("Sample Series 6", 5),
            volume("Sample Series 6", 1, audiobook: true), volume("Sample Series 6", 2, audiobook: true),
            volume("Sample Series 16", 1, comic: true), volume("Sample Series 16", 2, comic: true),
            volume("Sample Series 24", 1),
        ]
    }
}
#endif
