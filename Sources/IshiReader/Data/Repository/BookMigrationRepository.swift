import Foundation

/// Carries one book's progress, reading time and annotations onto a different library entry.
///
/// Exists for a specific accident. The server identifies a book by a hash of its *file* (see
/// `resolveBookIdentity`), so editing a book's metadata in Calibre -- which rewrites the file --
/// produces a new identity, and the library gains a second entry with none of the first one's
/// reading position, highlights or notes. Those are not lost; they are filed under a hash nothing
/// resolves to any more. This is the one route that moves them.
///
/// Deliberately not local-first, unlike everything else in this folder. There is nothing to cache
/// and nothing to queue: it rewrites server-side data for two books at once, and an outbox entry
/// replayed days later could land on a library that had moved on. If the server cannot be reached,
/// the answer is to try again later -- which the screen says.
public actor BookMigrationRepository {

    private let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func migrate(from source: String, to destination: String) async throws {
        try await api.send(IshiAPI.migrateBookData(from: source, to: destination))
    }
}
