import Foundation
import GRDB

/// The on-device database, ported from Room's `IshiReaderDatabase`.
///
/// Everything in here is either a cache of a server response or an outbox of writes the server
/// has not confirmed yet. That split is the whole design: the app reads and writes locally and a
/// reconciler pushes, so closing the app mid-chapter on a train does not lose the position, the
/// highlight, or the reading time.
///
/// `DatabasePool` rather than `DatabaseQueue`: a sync flush holds a write transaction for as long
/// as the network takes, and with a serialised queue the library screen's reads would block
/// behind it. A pool reads concurrently via WAL. Tests use an in-memory `DatabaseQueue`, which is
/// why everything here is typed against `DatabaseWriter` rather than a concrete class.
public final class IshiDatabase {

    public let writer: any DatabaseWriter

    /// Opens (creating if needed) the database in Application Support and migrates it.
    ///
    /// Application Support rather than Documents: this is derived state, not user documents.
    /// Nothing here is worth restoring from a backup -- it is all either re-fetchable from the
    /// server or, for the outbox tables, stale by the time a restore happens -- so the directory
    /// is excluded from backup.
    public static func openDefault() throws -> IshiDatabase {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        var directory = support.appendingPathComponent("IshiReader", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? directory.setResourceValues(resourceValues)

        let url = directory.appendingPathComponent("ishi-reader.sqlite")
        let pool = try DatabasePool(path: url.path, configuration: configuration())
        return try IshiDatabase(writer: pool)
    }

    /// For tests: an isolated in-memory database, migrated the same way.
    public static func inMemory() throws -> IshiDatabase {
        try IshiDatabase(writer: try DatabaseQueue(configuration: configuration()))
    }

    public init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    private static func configuration() -> Configuration {
        var configuration = Configuration()
        // Foreign keys are on by default in GRDB; stated explicitly because nothing here relies
        // on them yet and a future table that does should not have to discover the setting.
        configuration.foreignKeysEnabled = true
        return configuration
    }

    // MARK: - Migrations

    /// Deliberately not `eraseDatabaseOnSchemaChange`.
    ///
    /// The Android build sets `fallbackToDestructiveMigration()`, which is defensible there -- it
    /// is pre-release with no users whose data needs preserving. It is a worse fit here: the
    /// outbox tables hold writes the server has not seen, so a silent wipe on a schema change
    /// would discard a highlight or a reading session the user actually made, and it would do it
    /// without saying anything. Every schema change gets a real migration instead.
    public static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()

        // v1 is the whole of Room's version 10 in one step. There is no iOS release to migrate
        // from, so the ten Android versions do not need replaying -- only their end state.
        migrator.registerMigration("v1-initial") { db in
            // MARK: Reading position

            try db.create(table: "positions") { t in
                t.primaryKey("manifestUrl", .text)
                // The locator verbatim, as the navigator produced it. Not exploded into columns:
                // Readium owns that shape, and anything this app failed to model would be lost
                // the next time the position synced.
                t.column("locator", .text).notNull()
                // Pulled out of locator.locations.totalProgression at write time so a progress
                // dial can be drawn without reparsing. Informational only -- conflict resolution
                // goes by pendingSync, so paging back to re-read a chapter is never clobbered by
                // an older, further-along save.
                t.column("progression", .double)
                t.column("updatedAtMillis", .integer).notNull()
                t.column("pendingSync", .boolean).notNull()
            }

            /// The page-accurate percent the reader's own footer showed at save time, cached so
            /// the detail screen's dial and every cover's progress ring can show that same figure
            /// rather than the coarser totalProgression one, which drifts because chapters vary
            /// in text density.
            ///
            /// Its own table rather than a column on `positions` on purpose: this figure never
            /// leaves the device and never factors into sync, and keeping it out means the
            /// position sync path does not need to know it exists.
            try db.create(table: "exact_percents") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("percent", .double).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            // MARK: Library caches

            try db.create(table: "cached_books") { t in
                t.primaryKey("url", .text)
                t.column("book", .text).notNull()
            }

            // Single row: there is one prefs blob per signed-in user and only one user is ever
            // signed in on an install at a time. Same `id = 0` convention for every single-row
            // table below.
            try db.create(table: "cached_library_prefs") { t in
                t.primaryKey("id", .integer)
                t.column("prefs", .text).notNull()
            }

            try db.create(table: "pending_library_prefs_patch") { t in
                t.primaryKey("id", .integer)
                // The cumulative shallow-merged patch still owed to the server. Successive
                // offline edits merge into this one row rather than queueing separately, matching
                // the server's own merge semantics.
                t.column("patch", .text).notNull()
            }

            try db.create(table: "cached_user") { t in
                t.primaryKey("id", .integer)
                t.column("userId", .text).notNull()
                t.column("username", .text).notNull()
                t.column("name", .text)
                t.column("isAdmin", .boolean).notNull()
                t.column("avatarUrl", .text)
                t.column("needsPasswordSetup", .boolean).notNull()
                t.column("anilistConnected", .boolean).notNull()
                t.column("anilistScoreFormat", .text)
            }

            try db.create(table: "cached_user_stats") { t in
                t.primaryKey("id", .integer)
                t.column("booksInLibrary", .integer).notNull()
                t.column("booksStarted", .integer).notNull()
                t.column("booksFinished", .integer).notNull()
                t.column("totalReadingSeconds", .double).notNull()
                t.column("totalWordsRead", .integer).notNull()
                // Nullable, and the distinction matters: null means no eligible reading-speed
                // sample exists yet, which is not a rate of zero.
                t.column("averageWpm", .integer)
                t.column("currentStreakDays", .integer).notNull()
                t.column("highlightsCount", .integer).notNull()
                t.column("bookmarksCount", .integer).notNull()
                t.column("notesCount", .integer).notNull()
                t.column("audiobooksInLibrary", .integer).notNull()
                t.column("audiobooksStarted", .integer).notNull()
                t.column("audiobooksFinished", .integer).notNull()
                t.column("totalListeningSeconds", .double).notNull()
            }

            // MARK: Annotations

            // Highlights, bookmarks and notes share one pair of tables keyed by `kind` rather
            // than getting three near-identical pairs each.
            try db.create(table: "annotation_cache") { t in
                t.column("kind", .text).notNull()
                t.column("manifestUrl", .text).notNull()
                t.column("items", .text).notNull()
                t.column("updatedAtMillis", .integer).notNull()
                t.primaryKey(["kind", "manifestUrl"])
            }

            // An annotation write never needs merge arithmetic to be safe offline: every row is
            // an upsert-by-id or a delete-by-id, so replaying it later cannot clobber anything
            // else in the list the way a whole-value overwrite could.
            try db.create(table: "annotation_outbox") { t in
                t.column("kind", .text).notNull()
                t.column("manifestUrl", .text).notNull()
                t.column("itemId", .text).notNull()
                t.column("opType", .text).notNull()
                // Null for a delete.
                t.column("item", .text)
                t.column("updatedAtMillis", .integer).notNull()
                t.primaryKey(["kind", "manifestUrl", "itemId"])
            }

            // MARK: Reading time

            // cachedSeconds is the best-known total; lastSyncedBaselineSeconds is what this
            // device and the server last agreed on. The gap between them is this device's
            // unconfirmed delta, which the reconciler adds on top of a *fresh* server read rather
            // than overwriting it -- the route itself only accepts a whole-value write, so
            // reconciling client-side is what stops an offline session erasing time read
            // elsewhere. forceOverwrite marks the user's own "reset timer", which means "set it
            // to this", the opposite merge.
            try db.create(table: "reading_time_cache") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("cachedSeconds", .double).notNull()
                t.column("lastSyncedBaselineSeconds", .double).notNull()
                t.column("pendingSync", .boolean).notNull()
                t.column("forceOverwrite", .boolean).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            try db.create(table: "daily_reading_bucket_cache") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("buckets", .text).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            // Increments to add per date, not a snapshot -- folded onto a fresh server read
            // before the merged whole list is pushed back.
            try db.create(table: "pending_daily_reading_bucket_delta") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("deltaBuckets", .text).notNull()
                t.column("forceOverwrite", .boolean).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            // One global buffer per user, not per book: it carries the WPM estimate across book
            // switches. Hence the single row.
            try db.create(table: "reading_speed_sample_cache") { t in
                t.primaryKey("id", .integer)
                t.column("samples", .text).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            // Samples recorded since the last successful sync, appended onto a fresh server read
            // rather than this device's whole buffer being pushed -- that buffer, seeded from a
            // failed offline GET, was empty, and pushing it wiped every book's WPM history.
            try db.create(table: "pending_reading_speed_samples") { t in
                t.primaryKey("id", .integer)
                t.column("samples", .text).notNull()
            }

            // MARK: Listening time

            // Audiobook counterpart of reading_time_cache, with the same merge fields. startedAt
            // rides along because the route POSTs both together; it is a state marker, not an
            // accumulator, so it is simply this device's latest value.
            try db.create(table: "listening_time_cache") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("cachedSeconds", .double).notNull()
                t.column("lastSyncedBaselineSeconds", .double).notNull()
                t.column("startedAt", .double)
                t.column("pendingSync", .boolean).notNull()
                t.column("forceOverwrite", .boolean).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            try db.create(table: "daily_listening_bucket_cache") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("buckets", .text).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            try db.create(table: "pending_daily_listening_bucket_delta") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("deltaBuckets", .text).notNull()
                t.column("forceOverwrite", .boolean).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            // MARK: Counts

            // `posted` tracks whether this device has ever successfully told the server, since
            // the value is meant to be sent exactly once. An unposted local computation is
            // retried rather than dropped.
            try db.create(table: "word_count_cache") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("wordCount", .double).notNull()
                t.column("posted", .boolean).notNull()
            }

            // Read-only: the server computes this and the client never pushes it, so there is no
            // write conflict to resolve -- just a fallback so the page-count chip does not go
            // blank offline.
            try db.create(table: "page_count_cache") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("pageCount", .integer).notNull()
            }

            // A full-book page-count sweep, so a book opened again under dimensions it has
            // already been measured for never has to be re-swept. The key is the manifest URL
            // plus the settings and viewport fingerprint, one row per book+layout combination
            // ever measured on this device.
            try db.create(table: "exact_page_counts") { t in
                t.primaryKey("cacheKey", .text)
                t.column("resourcePageCounts", .text).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            // MARK: Comics

            // The only source for a comic's reading direction and synthesised chapter TOC: the
            // local CBZ reader never parses ComicInfo.xml, the server does. Without this, opening
            // a comic offline got neither.
            try db.create(table: "comic_reading_progression_cache") { t in
                t.primaryKey("manifestUrl", .text)
                t.column("response", .text).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            // MARK: AniList

            // Keyed by AniList's own mediaId, not a manifest URL: an entry represents a whole
            // series rather than one volume file. Doubles as the baseline an incoming progress
            // write is compared against, so a stale offline push can never regress a value that
            // has moved forward on AniList itself.
            try db.create(table: "cached_anilist_entry") { t in
                t.primaryKey("mediaId", .integer)
                t.column("media", .text).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }

            // One row per linked series, unlike the single-row prefs outbox: several series can
            // have independent unsynced edits at once. Holds only the fields actually pending --
            // a key's absence means "untouched", matching the route's presence-based patching.
            try db.create(table: "pending_anilist_patch") { t in
                t.primaryKey("mediaId", .integer)
                t.column("patch", .text).notNull()
                t.column("updatedAtMillis", .integer).notNull()
            }
        }

        return migrator
    }()
}

// MARK: - Shared conventions

/// Epoch milliseconds, the unit every `updatedAtMillis` column uses.
///
/// Kept as milliseconds rather than switching to `Date` so these values compare directly against
/// the timestamps the server sends, which are epoch milliseconds throughout.
public enum Millis {
    public static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    public static func date(_ millis: Int64) -> Date {
        Date(timeIntervalSince1970: Double(millis) / 1000)
    }
}

/// Which of the three annotation lists a row belongs to. Highlights, bookmarks and notes share
/// the cache and outbox tables, keyed by this.
public enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case highlight
    case bookmark
    case note
}

/// Whether an outbox row is a create-or-edit or a delete. The strings match the Android build's,
/// which is not required -- nothing shares this database -- but it keeps the two readable side by
/// side.
public enum AnnotationOp: String, Codable, Sendable {
    case upsert = "UPSERT"
    case delete = "DELETE"
}
