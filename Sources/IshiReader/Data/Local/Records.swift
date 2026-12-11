import Foundation
import GRDB

// The GRDB records for the tables created in `IshiDatabase.migrator`, one per Room `@Entity`.
//
// Properties whose type is not a plain SQLite value -- a `JSONValue`, an array of models -- are
// stored by GRDB as JSON text in a single column. That is what the Android build does too,
// hand-rolled: it declares those fields as `String` and encodes them at every call site. Letting
// GRDB do it keeps the types honest, so a caller cannot forget to decode. `RecordJSONTests`
// asserts the round trip rather than taking it on trust.
//
// The one convention worth stating: every single-row table uses `id = 0`. There is one signed-in
// user per install, so "the cached prefs" and "the pending patch" are singular things, not
// collections keyed by user.
public let singletonRowID = 0

// Stored as their raw strings in a TEXT column, not as JSON.
//
// Without this they would be Codable-but-not-a-SQLite-value and GRDB would JSON-encode them, so
// the column would literally contain `"highlight"` with the quote characters -- which makes every
// hand-written `WHERE kind = 'highlight'` silently match nothing. GRDB gives RawRepresentable
// types the right behaviour for free once the conformance is declared.
extension AnnotationKind: DatabaseValueConvertible {}
extension AnnotationOp: DatabaseValueConvertible {}

/// Stored as JSON text in a TEXT column, explicitly.
///
/// GRDB's automatic JSON encoding does not reach this type. It kicks in when a `Decodable`
/// property asks its decoder for a *keyed or unkeyed* container -- a struct or an array -- and
/// `JSONValue.init(from:)` asks for a single-value container instead, because a JSON value can be
/// a bare string or number as easily as an object. GRDB then hands it the raw column value, and
/// since the first thing that initialiser tries is `decode(Bool.self)`, a stored locator came
/// back as `.bool(false)`: the position silently reset to the start of the book on every launch.
///
/// Nothing failed. The write succeeded, the read succeeded, and the value was wrong. CI caught it
/// only because the round-trip test compared the whole locator rather than checking it was
/// non-nil -- which is the Phase 0 lesson showing up again in a new place.
///
/// Note that `[JSONValue]` and `[String: JSONValue]` properties were fine all along and still go
/// through GRDB's JSON path: the array and dictionary ask for containers, and the elements inside
/// are then decoded by a real `JSONDecoder`.
extension JSONValue: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue {
        do {
            return String(decoding: try IshiJSON.encode(self), as: UTF8.self).databaseValue
        } catch {
            // Only reachable for a non-finite Double, which JSON cannot represent and so can
            // never have been decoded from the wire -- it would have to be constructed in code.
            // Logged rather than swallowed, because the alternative to a loud complaint here is a
            // silently empty locator.
            Log.database.error("JSONValue could not be serialised for storage: \(String(describing: error), privacy: .public)")
            return .null
        }
    }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> JSONValue? {
        guard let text = String.fromDatabaseValue(dbValue) else { return nil }
        return try? IshiJSON.decode(JSONValue.self, from: Data(text.utf8))
    }
}

// MARK: - Reading position

public struct PositionRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "positions"

    public var manifestUrl: String
    public var locator: JSONValue
    public var progression: Double?
    public var updatedAtMillis: Int64
    public var pendingSync: Bool

    public init(
        manifestUrl: String,
        locator: JSONValue,
        progression: Double? = nil,
        updatedAtMillis: Int64 = Millis.now(),
        pendingSync: Bool
    ) {
        self.manifestUrl = manifestUrl
        self.locator = locator
        self.progression = progression
        self.updatedAtMillis = updatedAtMillis
        self.pendingSync = pendingSync
    }

    /// Builds a row with `progression` already derived, which is the only way it should ever be
    /// set -- the column exists so nothing has to reparse the locator, and a hand-set value that
    /// disagreed with the locator would show the wrong figure on the detail screen.
    public static func saving(
        manifestUrl: String,
        locator: JSONValue,
        pendingSync: Bool,
        at millis: Int64 = Millis.now()
    ) -> PositionRecord {
        PositionRecord(
            manifestUrl: manifestUrl,
            locator: locator,
            progression: progressionFromLocator(locator),
            updatedAtMillis: millis,
            pendingSync: pendingSync
        )
    }
}

public struct ExactPercentRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "exact_percents"

    public var manifestUrl: String
    public var percent: Double
    public var updatedAtMillis: Int64

    public init(manifestUrl: String, percent: Double, updatedAtMillis: Int64 = Millis.now()) {
        self.manifestUrl = manifestUrl
        self.percent = percent
        self.updatedAtMillis = updatedAtMillis
    }
}

// MARK: - Library caches

public struct CachedBookRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "cached_books"

    /// The library's own key: `Book.url`, which embeds the manifest URL.
    public var url: String
    public var book: Book

    public init(book: Book) {
        self.url = book.url
        self.book = book
    }
}

public struct CachedLibraryPrefsRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "cached_library_prefs"

    public var id: Int
    public var prefs: JSONValue

    public init(prefs: JSONValue) {
        self.id = singletonRowID
        self.prefs = prefs
    }
}

public struct PendingLibraryPrefsPatchRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "pending_library_prefs_patch"

    public var id: Int
    /// The cumulative patch still owed to the server, not a queue of individual edits.
    public var patch: [String: JSONValue]

    public init(patch: [String: JSONValue]) {
        self.id = singletonRowID
        self.patch = patch
    }
}

public struct CachedUserRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "cached_user"

    public var id: Int
    public var userId: String
    public var username: String
    public var name: String?
    public var isAdmin: Bool
    public var avatarUrl: String?
    public var needsPasswordSetup: Bool
    public var anilistConnected: Bool
    public var anilistScoreFormat: String?

    /// Flattened into columns rather than stored as a JSON blob like `cached_books`: this one is
    /// read on every launch to draw the top bar, and the fields are all plain scalars.
    ///
    /// The avatar image itself is not cached here. Keeping the URL is enough -- whatever loaded
    /// it last has it in an image cache, and that cache is better at this than a database column.
    public init(user: PublicUser) {
        self.id = singletonRowID
        self.userId = user.id
        self.username = user.username
        self.name = user.name
        self.isAdmin = user.isAdmin
        self.avatarUrl = user.avatarUrl
        self.needsPasswordSetup = user.needsPasswordSetup
        self.anilistConnected = user.anilistConnected
        self.anilistScoreFormat = user.anilistScoreFormat
    }

    public var user: PublicUser {
        PublicUser(
            id: userId,
            username: username,
            name: name,
            isAdmin: isAdmin,
            avatarUrl: avatarUrl,
            needsPasswordSetup: needsPasswordSetup,
            anilistConnected: anilistConnected,
            anilistScoreFormat: anilistScoreFormat
        )
    }
}

public struct CachedUserStatsRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "cached_user_stats"

    public var id: Int
    public var booksInLibrary: Int
    public var booksStarted: Int
    public var booksFinished: Int
    public var totalReadingSeconds: Double
    public var totalWordsRead: Int
    public var averageWpm: Int?
    public var currentStreakDays: Int
    public var highlightsCount: Int
    public var bookmarksCount: Int
    public var notesCount: Int
    public var audiobooksInLibrary: Int
    public var audiobooksStarted: Int
    public var audiobooksFinished: Int
    public var totalListeningSeconds: Double

    public init(stats: UserStats) {
        self.id = singletonRowID
        self.booksInLibrary = stats.booksInLibrary
        self.booksStarted = stats.booksStarted
        self.booksFinished = stats.booksFinished
        self.totalReadingSeconds = stats.totalReadingSeconds
        self.totalWordsRead = stats.totalWordsRead
        self.averageWpm = stats.averageWpm
        self.currentStreakDays = stats.currentStreakDays
        self.highlightsCount = stats.highlightsCount
        self.bookmarksCount = stats.bookmarksCount
        self.notesCount = stats.notesCount
        self.audiobooksInLibrary = stats.audiobooksInLibrary
        self.audiobooksStarted = stats.audiobooksStarted
        self.audiobooksFinished = stats.audiobooksFinished
        self.totalListeningSeconds = stats.totalListeningSeconds
    }

    public var stats: UserStats {
        UserStats(
            booksInLibrary: booksInLibrary,
            booksStarted: booksStarted,
            booksFinished: booksFinished,
            totalReadingSeconds: totalReadingSeconds,
            totalWordsRead: totalWordsRead,
            averageWpm: averageWpm,
            currentStreakDays: currentStreakDays,
            highlightsCount: highlightsCount,
            bookmarksCount: bookmarksCount,
            notesCount: notesCount,
            audiobooksInLibrary: audiobooksInLibrary,
            audiobooksStarted: audiobooksStarted,
            audiobooksFinished: audiobooksFinished,
            totalListeningSeconds: totalListeningSeconds
        )
    }
}

// MARK: - Annotations

/// Last-known merged list for one (kind, book) pair. The items stay opaque `JSONValue`s rather
/// than being decoded into `StoredHighlight`/`StoredBookmark`/`StoredNote` here, because one
/// table serves all three kinds and the row does not know which it holds -- the store that reads
/// it does.
public struct AnnotationCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "annotation_cache"

    public var kind: AnnotationKind
    public var manifestUrl: String
    public var items: [JSONValue]
    public var updatedAtMillis: Int64

    public init(
        kind: AnnotationKind,
        manifestUrl: String,
        items: [JSONValue],
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.kind = kind
        self.manifestUrl = manifestUrl
        self.items = items
        self.updatedAtMillis = updatedAtMillis
    }
}

public struct AnnotationOutboxRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "annotation_outbox"

    public var kind: AnnotationKind
    public var manifestUrl: String
    public var itemId: String
    public var opType: AnnotationOp
    /// Nil for a delete.
    public var item: JSONValue?
    public var updatedAtMillis: Int64

    public init(
        kind: AnnotationKind,
        manifestUrl: String,
        itemId: String,
        opType: AnnotationOp,
        item: JSONValue?,
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.kind = kind
        self.manifestUrl = manifestUrl
        self.itemId = itemId
        self.opType = opType
        self.item = item
        self.updatedAtMillis = updatedAtMillis
    }
}

// MARK: - Reading time

public struct ReadingTimeCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "reading_time_cache"

    public var manifestUrl: String
    /// The best-known total, and what the reader displays whether online or not.
    public var cachedSeconds: Double
    /// What this device and the server last agreed on.
    public var lastSyncedBaselineSeconds: Double
    public var pendingSync: Bool
    /// Set by the user's own "reset timer", which means "set it to this" rather than "add this".
    public var forceOverwrite: Bool
    public var updatedAtMillis: Int64

    public init(
        manifestUrl: String,
        cachedSeconds: Double,
        lastSyncedBaselineSeconds: Double,
        pendingSync: Bool,
        forceOverwrite: Bool = false,
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.manifestUrl = manifestUrl
        self.cachedSeconds = cachedSeconds
        self.lastSyncedBaselineSeconds = lastSyncedBaselineSeconds
        self.pendingSync = pendingSync
        self.forceOverwrite = forceOverwrite
        self.updatedAtMillis = updatedAtMillis
    }

    /// This device's own unconfirmed contribution -- what a reconciler adds on top of a fresh
    /// server read instead of overwriting with `cachedSeconds`.
    public var unsyncedDelta: Double { cachedSeconds - lastSyncedBaselineSeconds }
}

public struct DailyReadingBucketCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "daily_reading_bucket_cache"

    public var manifestUrl: String
    public var buckets: [DailyReadingBucket]
    public var updatedAtMillis: Int64

    public init(
        manifestUrl: String,
        buckets: [DailyReadingBucket],
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.manifestUrl = manifestUrl
        self.buckets = buckets
        self.updatedAtMillis = updatedAtMillis
    }
}

/// Increments to add per date, not a snapshot.
public struct PendingDailyReadingBucketDeltaRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "pending_daily_reading_bucket_delta"

    public var manifestUrl: String
    public var deltaBuckets: [DailyReadingBucket]
    public var forceOverwrite: Bool
    public var updatedAtMillis: Int64

    public init(
        manifestUrl: String,
        deltaBuckets: [DailyReadingBucket],
        forceOverwrite: Bool = false,
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.manifestUrl = manifestUrl
        self.deltaBuckets = deltaBuckets
        self.forceOverwrite = forceOverwrite
        self.updatedAtMillis = updatedAtMillis
    }
}

public struct ReadingSpeedSampleCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "reading_speed_sample_cache"

    public var id: Int
    public var samples: [ReadingSpeedSample]
    public var updatedAtMillis: Int64

    public init(samples: [ReadingSpeedSample], updatedAtMillis: Int64 = Millis.now()) {
        self.id = singletonRowID
        self.samples = samples
        self.updatedAtMillis = updatedAtMillis
    }
}

public struct PendingReadingSpeedSamplesRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "pending_reading_speed_samples"

    public var id: Int
    public var samples: [ReadingSpeedSample]

    public init(samples: [ReadingSpeedSample]) {
        self.id = singletonRowID
        self.samples = samples
    }
}

// MARK: - Listening time

public struct ListeningTimeCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "listening_time_cache"

    public var manifestUrl: String
    public var cachedSeconds: Double
    public var lastSyncedBaselineSeconds: Double
    /// A state marker, not an accumulator: this device's latest known value, carried because the
    /// route posts it alongside the counter.
    public var startedAt: Double?
    public var pendingSync: Bool
    public var forceOverwrite: Bool
    public var updatedAtMillis: Int64

    public init(
        manifestUrl: String,
        cachedSeconds: Double,
        lastSyncedBaselineSeconds: Double,
        startedAt: Double?,
        pendingSync: Bool,
        forceOverwrite: Bool = false,
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.manifestUrl = manifestUrl
        self.cachedSeconds = cachedSeconds
        self.lastSyncedBaselineSeconds = lastSyncedBaselineSeconds
        self.startedAt = startedAt
        self.pendingSync = pendingSync
        self.forceOverwrite = forceOverwrite
        self.updatedAtMillis = updatedAtMillis
    }

    public var unsyncedDelta: Double { cachedSeconds - lastSyncedBaselineSeconds }
}

public struct DailyListeningBucketCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "daily_listening_bucket_cache"

    public var manifestUrl: String
    public var buckets: [DailyListeningBucket]
    public var updatedAtMillis: Int64

    public init(
        manifestUrl: String,
        buckets: [DailyListeningBucket],
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.manifestUrl = manifestUrl
        self.buckets = buckets
        self.updatedAtMillis = updatedAtMillis
    }
}

public struct PendingDailyListeningBucketDeltaRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "pending_daily_listening_bucket_delta"

    public var manifestUrl: String
    public var deltaBuckets: [DailyListeningBucket]
    /// Set when a listen-through completes: the current listen's daily buckets should become
    /// empty, which is not the same as merging nothing in.
    public var forceOverwrite: Bool
    public var updatedAtMillis: Int64

    public init(
        manifestUrl: String,
        deltaBuckets: [DailyListeningBucket],
        forceOverwrite: Bool = false,
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.manifestUrl = manifestUrl
        self.deltaBuckets = deltaBuckets
        self.forceOverwrite = forceOverwrite
        self.updatedAtMillis = updatedAtMillis
    }
}

// MARK: - Counts

public struct WordCountCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "word_count_cache"

    public var manifestUrl: String
    public var wordCount: Double
    /// Whether this device has ever successfully told the server. The value is meant to be sent
    /// exactly once, so an unposted local computation is retried rather than dropped.
    public var posted: Bool

    public init(manifestUrl: String, wordCount: Double, posted: Bool) {
        self.manifestUrl = manifestUrl
        self.wordCount = wordCount
        self.posted = posted
    }
}

public struct PageCountCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "page_count_cache"

    public var manifestUrl: String
    public var pageCount: Int

    public init(manifestUrl: String, pageCount: Int) {
        self.manifestUrl = manifestUrl
        self.pageCount = pageCount
    }
}

public struct ExactPageCountRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "exact_page_counts"

    /// The manifest URL plus the settings and viewport fingerprint, joined.
    public var cacheKey: String
    /// Reading-order href to the real page count for that resource.
    public var resourcePageCounts: [String: Int]
    public var updatedAtMillis: Int64

    public init(
        cacheKey: String,
        resourcePageCounts: [String: Int],
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.cacheKey = cacheKey
        self.resourcePageCounts = resourcePageCounts
        self.updatedAtMillis = updatedAtMillis
    }

    /// The two halves are joined with a character that cannot appear in a layout fingerprint, so
    /// the key can never be ambiguous between two books.
    public static func key(manifestURL: String, layoutFingerprint: String) -> String {
        manifestURL + "\n" + layoutFingerprint
    }
}

// MARK: - Comics

public struct ComicReadingProgressionCacheRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "comic_reading_progression_cache"

    public var manifestUrl: String
    public var response: ReadingProgressionResponse
    public var updatedAtMillis: Int64

    public init(
        manifestUrl: String,
        response: ReadingProgressionResponse,
        updatedAtMillis: Int64 = Millis.now()
    ) {
        self.manifestUrl = manifestUrl
        self.response = response
        self.updatedAtMillis = updatedAtMillis
    }
}

// MARK: - AniList

public struct CachedAniListEntryRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "cached_anilist_entry"

    public var mediaId: Int
    public var media: AniListMedia
    public var updatedAtMillis: Int64

    public init(media: AniListMedia, updatedAtMillis: Int64 = Millis.now()) {
        self.mediaId = media.id
        self.media = media
        self.updatedAtMillis = updatedAtMillis
    }
}

public struct PendingAniListPatchRecord: Codable, FetchableRecord, PersistableRecord, Hashable, Sendable {
    public static let databaseTableName = "pending_anilist_patch"

    public var mediaId: Int
    /// Only the fields actually pending. A key's absence means "untouched since the last sync",
    /// matching the route's presence-based patching.
    public var patch: [String: JSONValue]
    public var updatedAtMillis: Int64

    public init(mediaId: Int, patch: [String: JSONValue], updatedAtMillis: Int64 = Millis.now()) {
        self.mediaId = mediaId
        self.patch = patch
        self.updatedAtMillis = updatedAtMillis
    }
}
