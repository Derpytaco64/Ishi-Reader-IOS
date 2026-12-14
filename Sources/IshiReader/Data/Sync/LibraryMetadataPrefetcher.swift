import Foundation

/// Fills in what a downloaded book's screens will need, before they need it.
///
/// A book downloaded for a flight shows its real reading position and its own highlights only if
/// those were fetched while there was still a server to fetch them from. Opening the book once
/// while online does that; downloading it does not. Android's `LibraryMetadataPrefetcher` closes
/// that gap and this is the same idea, with one difference worth stating: Android seeds nine
/// caches, including reading time, daily history and completed reads. Those repositories do not
/// exist here yet (Phases 6 and 8), so this seeds the three that do -- position, and the three
/// annotation lists.
///
/// Every repository it calls is local-first and caches a successful fetch itself, so this is
/// nothing more than asking for the same things a reader's own screens would ask for. There is no
/// merge arithmetic here and nothing to retry precisely: a book this misses catches up the next
/// time the app is opened, or the next time anything looks at it.
public actor LibraryMetadataPrefetcher {

    private let library: LibraryRepository
    private let downloads: BookDownloadRepository
    private let positions: PositionRepository
    private let annotations: AnnotationsRepository

    public init(
        library: LibraryRepository,
        downloads: BookDownloadRepository,
        positions: PositionRepository,
        annotations: AnnotationsRepository
    ) {
        self.library = library
        self.downloads = downloads
        self.positions = positions
        self.annotations = annotations
    }

    /// Every book with a file on this device.
    ///
    /// The library fetch is both the list and the reachability check: a sweep that cannot reach
    /// the server has nothing to seed any cache *with*, and one round trip answering both
    /// questions beats a dedicated ping. A stale answer -- the cache, because the server could
    /// not be reached -- ends the sweep, which is what stops a phone that has been offline all
    /// week from spending four timeouts per downloaded book every time a background task fires.
    public func prefetchAllDownloaded() async {
        guard let fetch = try? await library.fetchBooks(), !fetch.isStale else { return }
        guard !fetch.books.isEmpty else { return }

        let present = await downloads.downloaded(from: fetch.books.map(\.manifestURL))
        for book in fetch.books where present.contains(book.manifestURL) {
            await prefetch(book)
        }
    }

    /// Everything one book's detail screen and reader would otherwise fetch on first online view.
    public func prefetch(_ book: Book) async {
        let manifestURL = book.manifestURL

        // Reconcile rather than `position(manifestURL:)`: both do the same round trip, but this
        // one says what it is for -- the local row is being brought in line with the server while
        // there still is one.
        await positions.reconcile(manifestURL: manifestURL)

        // An audiobook's annotations are the listening-side lists, which Phase 6 brings. For
        // everything else, the three the reader and the detail screen draw.
        guard !book.isAudiobook else { return }
        _ = await annotations.all(StoredHighlight.self, manifestURL: manifestURL)
        _ = await annotations.all(StoredBookmark.self, manifestURL: manifestURL)
        _ = await annotations.all(StoredNote.self, manifestURL: manifestURL)
    }
}
