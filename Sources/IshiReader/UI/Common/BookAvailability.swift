import SwiftUI

/// What every grid in the app needs to know about a book it is about to draw: whether it is on
/// this device, and whether that matters right now.
///
/// Ports `LocalBookAvailability` plus `DownloadedOnlyFilter`, which are two composition locals on
/// Android and one object here -- they answer the same question from the same two facts, and
/// splitting them would mean every screen reading two environment values to draw one cover.
///
/// **Held in the environment rather than in each view model.** Four screens draw covers, and the
/// download set is one listing of one directory; giving each view model its own copy would mean
/// four listings per refresh and four chances for them to disagree about the same book.
/// **Not `@MainActor`, deliberately.** An `EnvironmentKey`'s default value is a static property
/// with no isolation at all, so a main-actor-isolated class cannot supply one -- not even through
/// a `nonisolated` initialiser, since that initialiser may not write isolated stored properties
/// either. Everything that writes to this is already on the main actor (a view, or the shell), and
/// the one write that follows an `await` says so for itself.
@Observable
public final class BookAvailability {

    /// Manifest URLs with a file on disk. Empty until the first refresh, which is the honest
    /// default: nothing is known to be downloaded yet, and `isDimmed` only acts while offline.
    public private(set) var downloaded: Set<String> = []

    /// Whether the last library fetch fell back to the cache. Set by whichever screen refreshed
    /// most recently -- they all report it as `isStale`, which is a more accurate answer than any
    /// network-level check could give: the question is whether *this server* could be reached,
    /// and a phone with four bars of signal and a self-hosted server at home is offline for every
    /// purpose this app has.
    public var isOffline = false

    /// The library's "only downloaded books" switch. Per device, not per account -- which books
    /// are downloaded differs between a phone and an iPad, and a shared value would hide books
    /// that are sitting right there on one of them.
    public var showDownloadedOnly: Bool {
        didSet {
            guard showDownloadedOnly != oldValue else { return }
            preferences?.showDownloadedOnly = showDownloadedOnly
        }
    }

    private let downloads: BookDownloadRepository?
    private let preferences: AppPreferences?

    public init(downloads: BookDownloadRepository? = nil, preferences: AppPreferences? = nil) {
        self.downloads = downloads
        self.preferences = preferences
        self.showDownloadedOnly = preferences?.showDownloadedOnly ?? false
    }

    /// For previews, the screenshot harness and the environment's own default, none of which
    /// have a repository to ask.
    public init(
        downloaded: Set<String>,
        isOffline: Bool = false,
        showDownloadedOnly: Bool = false
    ) {
        self.downloads = nil
        self.preferences = nil
        self.downloaded = downloaded
        self.isOffline = isOffline
        self.showDownloadedOnly = showDownloadedOnly
    }

    /// Re-reads which of these books are on disk, in one directory listing.
    ///
    /// `@MainActor` because the write below happens *after* an await, and a continuation resumes
    /// wherever it likes: without this the observable state a view is reading would be mutated
    /// off the main actor.
    @MainActor
    public func refresh(for books: [Book]) async {
        guard let downloads else { return }
        downloaded = await downloads.downloaded(from: books.map(\.manifestURL))
    }

    public func isDownloaded(_ book: Book) -> Bool {
        downloaded.contains(book.manifestURL)
    }

    /// Half opacity, because tapping it would start a download that cannot happen. Only while
    /// offline: a book that is merely not downloaded yet is perfectly openable otherwise, and
    /// dimming it would make most of a healthy library look broken.
    public func isDimmed(_ book: Book) -> Bool {
        isOffline && !isDownloaded(book)
    }

    /// The books to draw. A no-op unless the switch is on.
    public func filtered(_ books: [Book]) -> [Book] {
        guard showDownloadedOnly else { return books }
        return books.filter(isDownloaded)
    }

    /// For a row that bundles several books -- a series on the Series tab. Kept if *any* volume is
    /// downloaded, so a part-downloaded series still appears and filters down inside itself;
    /// only a series with nothing on the device disappears.
    public func keepsAny(_ books: [Book]) -> Bool {
        guard showDownloadedOnly else { return true }
        return books.contains(where: isDownloaded)
    }
}

// MARK: - Environment

/// Nothing downloaded and not offline, which is what a preview or a screenshot should render --
/// and, for the app itself, what is true for the instant before `MainTabsScreen` provides the
/// real one. Shared, so nothing should write to it; every screen that writes has the real one.
private struct BookAvailabilityKey: EnvironmentKey {
    static let defaultValue = BookAvailability(downloaded: [])
}

extension EnvironmentValues {
    public var bookAvailability: BookAvailability {
        get { self[BookAvailabilityKey.self] }
        set { self[BookAvailabilityKey.self] = newValue }
    }
}

extension View {
    public func bookAvailability(_ availability: BookAvailability) -> some View {
        environment(\.bookAvailability, availability)
    }
}
