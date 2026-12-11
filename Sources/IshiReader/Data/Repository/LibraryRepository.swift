import Foundation
import GRDB

/// A library listing, plus where it came from.
///
/// `isStale` is the distinction the library screen actually needs: a server that is merely
/// unreachable must not erase the books on screen, but the user does need to know that the
/// undownloaded ones cannot be opened right now.
public struct LibraryFetch: Hashable, Sendable {
    public let books: [Book]
    /// True when these came from the on-device cache because the server could not be reached.
    public let isStale: Bool
}

public enum LibraryError: Error, LocalizedError {
    /// The server could not be reached *and* nothing has ever been cached -- a first launch with
    /// no connectivity. The only case where an unreachable server is a hard failure.
    case noLibraryAvailable

    public var errorDescription: String? {
        switch self {
        case .noLibraryAvailable:
            return "Couldn't reach the server, and there's no saved library on this device yet."
        }
    }
}

/// The book list.
///
/// Every fetch that succeeds is persisted, and every fetch that fails falls back to that
/// persisted copy. The consequence worth stating: an unreachable server is *not* an error here.
/// Only a genuinely empty cache is.
public final class LibraryRepository {

    private let api: APIClient
    private let database: IshiDatabase

    public init(api: APIClient, database: IshiDatabase) {
        self.api = api
        self.database = database
    }

    /// The last known library with no network call at all, so the grid can paint immediately on
    /// launch and only show a loading state when there is genuinely nothing to show yet.
    public func cachedBooks() async throws -> [Book] {
        try await database.writer.read { database in
            try CachedBookRecord.fetchAll(database).map(\.book)
        }
    }

    public func fetchBooks() async throws -> LibraryFetch {
        do {
            let books = try await api.send(IshiAPI.books(), as: BooksResponse.self).books
            try? await replaceCache(with: books)
            return LibraryFetch(books: books, isStale: false)
        } catch {
            let cached = (try? await cachedBooks()) ?? []
            guard !cached.isEmpty else {
                Log.network.error("library fetch failed with nothing cached to fall back to")
                throw LibraryError.noLibraryAvailable
            }
            Log.network.info("library fetch failed; showing \(cached.count) cached books")
            return LibraryFetch(books: cached, isStale: true)
        }
    }

    /// Looks a book up by its manifest URL, which is what every other route is keyed by. The
    /// server has no single-book endpoint, so the detail screen resolves against the cache.
    public func cachedBook(manifestURL: String) async throws -> Book? {
        try await cachedBooks().first { $0.manifestURL == manifestURL }
    }

    /// Clears the *server's* in-memory manifest cache, so the next listing re-resolves every
    /// book's title, author and cover from its file. Returns how many entries were dropped.
    ///
    /// The local image cache is the caller's business, not this type's.
    public func clearServerManifestCache() async throws -> Int {
        try await api.send(IshiAPI.clearManifestCache(), as: ClearedManifestCacheResponse.self)
            .clearedCount
    }

    // MARK: - Private

    /// Replace rather than merge: a book deleted from the server's folder has to disappear here
    /// too, and an upsert-only write would leave it on the shelf forever.
    private func replaceCache(with books: [Book]) async throws {
        try await database.writer.write { database in
            _ = try CachedBookRecord.deleteAll(database)
            for book in books {
                try CachedBookRecord(book: book).insert(database)
            }
        }
    }
}
