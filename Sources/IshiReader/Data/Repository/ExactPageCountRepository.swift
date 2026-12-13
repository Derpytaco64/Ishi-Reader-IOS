import Foundation
import GRDB

/// Where a full-book page-count sweep is kept, so it is only ever done once.
///
/// Keyed by manifest URL plus layout fingerprint (see
/// ``ReaderSettings/layoutFingerprint(width:height:)``), so reopening a book at settings it has
/// already been measured at gets its exact page count instantly instead of spending minutes
/// re-measuring.
///
/// **Partial results are stored too, and that is not an optimisation.** A sweep of a long book
/// runs for minutes; without checkpoints, leaving the book mid-sweep discards every resource
/// measured so far. On the 555-resource web novel the Android build was tuned against, a reader
/// who never sits still for the whole sweep would never get a page count at all. Partials live
/// in the same table under a suffixed key rather than behind their own column -- the row is read
/// and written whole either way, and this table's schema is already shipped.
///
/// Local-only and never synced. A page count is a fact about *this device's* screen at *these*
/// settings; sending one to the server would be sending an answer to a question no other client
/// asked.
public actor ExactPageCountRepository {

    private let database: IshiDatabase

    public init(database: IshiDatabase) {
        self.database = database
    }

    // MARK: - Keys

    public static func cacheKey(manifestURL: String, fingerprint: String) -> String {
        ExactPageCountRecord.key(manifestURL: manifestURL, layoutFingerprint: fingerprint)
    }

    /// Distinguishes an interrupted sweep's checkpoint from the finished sweep of the same book
    /// at the same layout.
    ///
    /// Safe to append because a cache key is `manifestURL \n fingerprint` and a fingerprint is a
    /// `|`-joined list of numbers and enum names -- it can contain no newline, so no complete key
    /// can ever collide with a partial one.
    private static func partialKey(_ cacheKey: String) -> String {
        cacheKey + "\npartial"
    }

    // MARK: - Reading

    /// A finished sweep, or nil.
    public func counts(forKey cacheKey: String) async -> [String: Int]? {
        await read(cacheKey)
    }

    /// What an interrupted sweep got through, for the next one to resume from.
    ///
    /// Deliberately not returned by ``counts(forKey:)``: a partial is not a page count for the
    /// book, and applying one would show a total wrong by however much is still unmeasured.
    public func partialCounts(forKey cacheKey: String) async -> [String: Int]? {
        await read(Self.partialKey(cacheKey))
    }

    // MARK: - Writing

    public func save(_ counts: [String: Int], forKey cacheKey: String) async {
        await write(counts, key: cacheKey)
    }

    /// Checkpoints a sweep in progress. Each checkpoint supersedes the last wholesale, since each
    /// is a superset of the one before.
    public func savePartial(_ counts: [String: Int], forKey cacheKey: String) async {
        await write(counts, key: Self.partialKey(cacheKey))
    }

    /// Drops the resume checkpoint once its sweep has finished and been stored whole, so nothing
    /// later resumes from a partial that is now both redundant and behind.
    public func clearPartial(forKey cacheKey: String) async {
        try? await database.writer.write { database in
            _ = try ExactPageCountRecord
                .filter(Column("cacheKey") == Self.partialKey(cacheKey))
                .deleteAll(database)
        }
    }

    /// Every cached sweep for one book, at every layout, checkpoints included.
    ///
    /// What the reader's "Recalculate page numbers" action calls. By prefix rather than by the
    /// current key on purpose: the broken sweep is not necessarily the one the reader is looking
    /// at -- a resource that timed out and fell back to one page is wrong at whatever layout it
    /// was measured under -- and including the checkpoints stops a recalculate resuming the very
    /// sweep it was asked to throw away.
    public func deleteAll(manifestURL: String) async {
        let prefix = Self.escapingWildcards(manifestURL + "\n")
        try? await database.writer.write { database in
            _ = try ExactPageCountRecord
                .filter(Column("cacheKey").like(prefix + "%", escape: Self.likeEscape))
                .deleteAll(database)
        }
    }

    /// The escape character ``escapingWildcards(_:)`` prefixes a literal wildcard with.
    private static let likeEscape = "\\"

    /// `LIKE`'s own wildcards, escaped, so a manifest URL containing one matches literally.
    ///
    /// Not hypothetical: a manifest URL is `/read/manifest/<base64>` and that base64 arrives
    /// percent-encoded, so `%3D` is the common case rather than the odd one. Unescaped, deleting
    /// the sweeps for `.../aGVsbG8%3D` would also delete them for every other book whose key
    /// starts `.../aGVsbG8` and contains a `D` -- silently, and only for some books.
    private static func escapingWildcards(_ value: String) -> String {
        value
            .replacingOccurrences(of: likeEscape, with: likeEscape + likeEscape)
            .replacingOccurrences(of: "%", with: likeEscape + "%")
            .replacingOccurrences(of: "_", with: likeEscape + "_")
    }

    // MARK: - Internals

    private func read(_ key: String) async -> [String: Int]? {
        let record = try? await database.writer.read { database in
            try ExactPageCountRecord.fetchOne(database, key: key)
        }
        guard let counts = record?.resourcePageCounts, !counts.isEmpty else { return nil }
        return counts
    }

    private func write(_ counts: [String: Int], key: String) async {
        do {
            try await database.writer.write { database in
                try ExactPageCountRecord(cacheKey: key, resourcePageCounts: counts)
                    .save(database)
            }
        } catch {
            // A page count is a cache, so a failed write costs a re-sweep rather than anything
            // the reader loses. Worth a line, not worth failing the sweep that produced it.
            Log.reader.error(
                "could not cache a page-count sweep: \(String(describing: error), privacy: .public)"
            )
        }
    }
}
