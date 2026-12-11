import XCTest
import GRDB
@testable import IshiReader

/// The schema and every record's round trip.
///
/// This is the reason the plan chose GRDB over SwiftData. These tables are not a cache that can
/// be thrown away on a miss -- the outbox ones hold highlights and reading sessions the server
/// has never seen. A schema that silently fails to persist a column loses the user's work, and a
/// headless test is the only way to see it without a Mac.
final class DatabaseTests: XCTestCase {

    private var db: IshiDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        db = try IshiDatabase.inMemory()
    }

    override func tearDown() {
        db = nil
        super.tearDown()
    }

    // MARK: - Schema

    /// Every table the migration claims to create, named explicitly. A typo in a `create(table:)`
    /// would otherwise only surface as a runtime "no such table" on whichever screen uses it.
    func testEveryTableExists() throws {
        let expected = [
            "annotation_cache",
            "annotation_outbox",
            "cached_anilist_entry",
            "cached_books",
            "cached_library_prefs",
            "cached_user",
            "cached_user_stats",
            "comic_reading_progression_cache",
            "daily_listening_bucket_cache",
            "daily_reading_bucket_cache",
            "exact_page_counts",
            "exact_percents",
            "listening_time_cache",
            "page_count_cache",
            "pending_anilist_patch",
            "pending_daily_listening_bucket_delta",
            "pending_daily_reading_bucket_delta",
            "pending_library_prefs_patch",
            "pending_reading_speed_samples",
            "reading_speed_sample_cache",
            "reading_time_cache",
            "word_count_cache",
            "positions",
        ]
        try db.writer.read { database in
            for table in expected {
                XCTAssertTrue(try database.tableExists(table), "missing table: \(table)")
            }
        }
        // Room's version 10 had 23 entities; this is the same count, so a table cannot have been
        // dropped on the way across without the number changing.
        XCTAssertEqual(expected.count, 23)
    }

    func testMigrationIsIdempotent() throws {
        // Migrating an already-migrated database must be a no-op, not an error -- it runs on
        // every launch.
        XCTAssertNoThrow(try IshiDatabase.migrator.migrate(db.writer))
    }

    /// Composite keys are the easiest thing to get wrong in a translated schema, and getting one
    /// wrong means a second highlight on the same book overwrites the first.
    func testCompositePrimaryKeys() throws {
        try db.writer.read { database in
            XCTAssertEqual(
                try database.primaryKey("annotation_cache").columns,
                ["kind", "manifestUrl"]
            )
            XCTAssertEqual(
                try database.primaryKey("annotation_outbox").columns,
                ["kind", "manifestUrl", "itemId"]
            )
            XCTAssertEqual(try database.primaryKey("positions").columns, ["manifestUrl"])
        }
    }

    // MARK: - Round trips

    /// A locator is the one value in this database that must come back byte-for-byte equivalent:
    /// it is handed straight back to Readium to reopen the book, and to the server as the user's
    /// place in it.
    func testPositionRoundTripsWithItsFullLocator() throws {
        let locator = try XCTUnwrap(
            try Fixture.decode(HighlightsResponse.self, from: "userdata_highlights.json")
                .items.first?.locator
        )

        let record = PositionRecord.saving(
            manifestUrl: "https://readium.example.test/webpub/abc/manifest.json",
            locator: locator,
            pendingSync: true,
            at: 1_765_000_000_000
        )
        try db.writer.write { try record.insert($0) }

        let loaded = try db.writer.read { database in
            try PositionRecord.fetchOne(database, key: record.manifestUrl)
        }
        let fetched = try XCTUnwrap(loaded)

        XCTAssertEqual(fetched.locator, locator, "the locator must survive storage intact")
        XCTAssertEqual(
            fetched.locator["locations"]?["cssSelector"]?.stringValue,
            "body > section > p:nth-child(12)",
            "a key no Swift model declares must still come back"
        )
        XCTAssertTrue(fetched.pendingSync)
        XCTAssertEqual(fetched.updatedAtMillis, 1_765_000_000_000)
    }

    /// A bare `JSONValue` column holds JSON text, and the value that comes back is the value that
    /// went in.
    ///
    /// Worth its own test because the first attempt looked like it worked. GRDB's automatic JSON
    /// encoding only applies to properties that ask their decoder for a keyed or unkeyed
    /// container; `JSONValue` asks for a single value, so GRDB handed it the raw column and
    /// `init(from:)` -- which tries `Bool` first -- turned a whole locator into `false`. The write
    /// and the read both succeeded. Nothing warned.
    func testBareJSONValueColumnsHoldJSONText() throws {
        let locator: JSONValue = [
            "href": "chapter-3.xhtml",
            "locations": ["position": 42, "totalProgression": 0.1187],
        ]
        try db.writer.write {
            try PositionRecord.saving(manifestUrl: "m", locator: locator, pendingSync: false)
                .insert($0)
        }

        let raw = try db.writer.read { database in
            try String.fetchOne(database, sql: "SELECT locator FROM positions")
        }
        let text = try XCTUnwrap(raw)
        XCTAssertTrue(text.hasPrefix("{"), "the column must hold JSON text, got: \(text)")
        XCTAssertTrue(text.contains("\"href\""))
        XCTAssertEqual(
            try IshiJSON.decode(JSONValue.self, from: Data(text.utf8)),
            locator,
            "the stored text must parse back to exactly what was stored"
        )

        let loaded = try db.writer.read { try PositionRecord.fetchOne($0, key: "m") }
        XCTAssertEqual(try XCTUnwrap(loaded).locator, locator)
    }

    /// Every JSON case, not just objects: a locator is usually an object but `JSONValue` is also
    /// what the opaque annotation items and prefs blobs are made of, and the single-value-container
    /// bug above would have hit a bare string or number just as hard.
    func testEveryJSONValueCaseRoundTripsThroughAColumn() throws {
        let cases: [JSONValue] = [
            .null,
            .bool(true),
            .bool(false),
            .int(0),
            .int(-42),
            .double(1765000222000.789),
            .string(""),
            .string("a string that is not JSON"),
            .array([]),
            .array([1, "two", 3.5, true, nil]),
            .object([:]),
            .object(["nested": ["deep": [1, 2]]]),
        ]
        for (index, value) in cases.enumerated() {
            let key = "case-\(index)"
            try db.writer.write {
                try PositionRecord(manifestUrl: key, locator: value, pendingSync: false).insert($0)
            }
            let loaded = try db.writer.read { try PositionRecord.fetchOne($0, key: key) }
            XCTAssertEqual(try XCTUnwrap(loaded).locator, value, "case \(index) did not survive")
        }
    }

    /// An outbox upsert row carries the item itself, so the non-nil side of a `JSONValue?` column
    /// needs the same guarantee -- only the nil side was covered before.
    func testOptionalJSONValueColumnsRoundTripBothWays() throws {
        let item: JSONValue = ["id": "h1", "color": "yellow", "createdAt": 1765000000000.123]
        try db.writer.write {
            try AnnotationOutboxRecord(
                kind: .highlight,
                manifestUrl: "m",
                itemId: "h1",
                opType: .upsert,
                item: item
            ).insert($0)
        }
        let loaded = try db.writer.read { try AnnotationOutboxRecord.fetchAll($0) }
        XCTAssertEqual(try XCTUnwrap(loaded.first).item, item)
    }

    /// `progression` exists so a progress dial can be drawn without reparsing the locator. It is
    /// only ever correct if it is derived at write time, which is what `saving` is for.
    func testProgressionIsDerivedFromTheLocator() throws {
        let record = PositionRecord.saving(
            manifestUrl: "m",
            locator: ["locations": ["totalProgression": 0.4213]],
            pendingSync: false
        )
        XCTAssertEqual(try XCTUnwrap(record.progression), 0.4213, accuracy: 1e-9)

        try db.writer.write { try record.insert($0) }
        let loaded = try db.writer.read { try PositionRecord.fetchOne($0, key: "m") }
        XCTAssertEqual(try XCTUnwrap(loaded?.progression), 0.4213, accuracy: 1e-9)
    }

    func testPositionWithoutProgressionStoresNull() throws {
        let record = PositionRecord.saving(manifestUrl: "m", locator: [:], pendingSync: false)
        XCTAssertNil(record.progression)
        try db.writer.write { try record.insert($0) }
        let loaded = try db.writer.read { try PositionRecord.fetchOne($0, key: "m") }
        XCTAssertNil(try XCTUnwrap(loaded).progression)
    }

    /// Saving a position again must replace the row, not fail on the primary key -- it happens on
    /// every locator change while reading.
    func testSavingAPositionTwiceReplacesIt() throws {
        let first = PositionRecord.saving(
            manifestUrl: "m",
            locator: ["locations": ["totalProgression": 0.1]],
            pendingSync: true,
            at: 1000
        )
        let second = PositionRecord.saving(
            manifestUrl: "m",
            locator: ["locations": ["totalProgression": 0.2]],
            pendingSync: false,
            at: 2000
        )
        try db.writer.write { database in
            try first.save(database)
            try second.save(database)
        }

        let all = try db.writer.read { try PositionRecord.fetchAll($0) }
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(try XCTUnwrap(all.first?.progression), 0.2, accuracy: 1e-9)
        XCTAssertEqual(all.first?.updatedAtMillis, 2000)
    }

    /// The whole `Book` goes in as one JSON column rather than twenty-three. It is a read-only
    /// cache that is never queried by field, and exploding it would mean re-deriving `series` and
    /// `tags` as separate tables for nothing.
    func testCachedBookRoundTripsEveryField() throws {
        let books = try Fixture.decode(BooksResponse.self, from: "books.json").books
        try db.writer.write { database in
            for book in books { try CachedBookRecord(book: book).insert(database) }
        }

        let loaded = try db.writer.read { try CachedBookRecord.fetchAll($0) }
        XCTAssertEqual(loaded.count, books.count)

        let byURL = Dictionary(uniqueKeysWithValues: loaded.map { ($0.url, $0.book) })
        for book in books {
            XCTAssertEqual(byURL[book.url], book, "\(book.title) did not round trip")
        }

        // Spot-check the fields most likely to be dropped by a lossy encoder.
        let audiobook = try XCTUnwrap(books.first { $0.isAudiobook })
        let stored = try XCTUnwrap(byURL[audiobook.url])
        XCTAssertEqual(stored.narrators, audiobook.narrators)
        XCTAssertEqual(stored.series?.name, audiobook.series?.name)
        XCTAssertEqual(
            try XCTUnwrap(stored.duration),
            try XCTUnwrap(audiobook.duration),
            accuracy: 1e-9
        )
        XCTAssertEqual(stored.rendition, "Audiobook")

        // And the absent-not-null case: a plain EPUB has no `rendition` key at all, which must
        // still come back as nil rather than as the string "null".
        let epub = try XCTUnwrap(books.first { !$0.isAudiobook && !$0.isComic })
        XCTAssertNil(try XCTUnwrap(byURL[epub.url]).rendition)
    }

    /// `addedAt` is a fractional epoch-millisecond value. SQLite stores it as a REAL, and if that
    /// lost precision the library's date-added sort would scramble books added in the same
    /// second.
    func testFractionalTimestampsSurviveSQLite() throws {
        let book = Book(
            title: "t",
            author: "a",
            cover: "/c.jpg",
            url: "/read/manifest/x",
            addedAt: 1_792_043_090_364.5405
        )
        try db.writer.write { try CachedBookRecord(book: book).insert($0) }
        let loaded = try db.writer.read { try CachedBookRecord.fetchOne($0, key: book.url) }
        XCTAssertEqual(
            try XCTUnwrap(loaded?.book.addedAt).bitPattern,
            1_792_043_090_364.5405.bitPattern
        )
    }

    func testAnnotationCacheKeepsOpaqueItems() throws {
        let items = try Fixture.decode(JSONValue.self, from: "userdata_notes.json")["items"]
        let array = try XCTUnwrap(items?.arrayValue)

        try db.writer.write {
            try AnnotationCacheRecord(kind: .note, manifestUrl: "m", items: array).insert($0)
        }
        let loaded = try db.writer.read {
            try AnnotationCacheRecord.fetchOne($0, key: ["kind": AnnotationKind.note, "manifestUrl": "m"])
        }
        XCTAssertEqual(try XCTUnwrap(loaded).items, array)
    }

    /// The three kinds share one table, so the composite key is the only thing stopping a
    /// bookmark list from overwriting a highlight list for the same book.
    func testThreeKindsCoexistForOneBook() throws {
        try db.writer.write { database in
            for kind in AnnotationKind.allCases {
                try AnnotationCacheRecord(
                    kind: kind,
                    manifestUrl: "m",
                    items: [.string(kind.rawValue)]
                ).insert(database)
            }
        }
        let loaded = try db.writer.read { try AnnotationCacheRecord.fetchAll($0) }
        XCTAssertEqual(loaded.count, 3)
        XCTAssertEqual(Set(loaded.map(\.kind)), Set(AnnotationKind.allCases))
    }

    /// Enum columns hold their raw string, not a JSON-quoted one. Getting this wrong makes every
    /// `WHERE kind = 'highlight'` match nothing while every Swift-side read still works, which
    /// would be a very confusing afternoon.
    func testEnumColumnsStoreRawStrings() throws {
        try db.writer.write {
            try AnnotationOutboxRecord(
                kind: .highlight,
                manifestUrl: "m",
                itemId: "h1",
                opType: .upsert,
                item: ["id": "h1", "color": "yellow"]
            ).insert($0)
        }

        try db.writer.read { database in
            XCTAssertEqual(
                try String.fetchOne(database, sql: "SELECT kind FROM annotation_outbox"),
                "highlight"
            )
            XCTAssertEqual(
                try String.fetchOne(database, sql: "SELECT opType FROM annotation_outbox"),
                "UPSERT"
            )
        }

        let matched = try db.writer.read { database in
            try AnnotationOutboxRecord.filter(sql: "kind = 'highlight'").fetchCount(database)
        }
        XCTAssertEqual(matched, 1, "a raw SQL filter on the enum column must match")
    }

    /// A delete row carries no item. The column has to accept null rather than store the string
    /// "null".
    func testOutboxDeleteRowHasNoItem() throws {
        try db.writer.write {
            try AnnotationOutboxRecord(
                kind: .bookmark,
                manifestUrl: "m",
                itemId: "b1",
                opType: .delete,
                item: nil
            ).insert($0)
        }
        let loaded = try db.writer.read { try AnnotationOutboxRecord.fetchAll($0) }
        XCTAssertNil(try XCTUnwrap(loaded.first).item)

        let isNull = try db.writer.read { database in
            try Bool.fetchOne(
                database,
                sql: "SELECT item IS NULL FROM annotation_outbox"
            )
        }
        XCTAssertEqual(isNull, true, "nil must be SQL NULL, not the text \"null\"")
    }

    func testReadingTimeDeltaIsTheUnsyncedPart() throws {
        let record = ReadingTimeCacheRecord(
            manifestUrl: "m",
            cachedSeconds: 1234.5,
            lastSyncedBaselineSeconds: 1000,
            pendingSync: true
        )
        XCTAssertEqual(record.unsyncedDelta, 234.5, accuracy: 1e-9)

        try db.writer.write { try record.insert($0) }
        let loaded = try db.writer.read { try ReadingTimeCacheRecord.fetchOne($0, key: "m") }
        XCTAssertEqual(try XCTUnwrap(loaded).unsyncedDelta, 234.5, accuracy: 1e-9)
        XCTAssertFalse(try XCTUnwrap(loaded).forceOverwrite)
    }

    func testListeningTimeStartedAtCanBeNull() throws {
        let stopped = ListeningTimeCacheRecord(
            manifestUrl: "m",
            cachedSeconds: 60,
            lastSyncedBaselineSeconds: 0,
            startedAt: nil,
            pendingSync: true
        )
        try db.writer.write { try stopped.insert($0) }
        let loaded = try db.writer.read { try ListeningTimeCacheRecord.fetchOne($0, key: "m") }
        XCTAssertNil(try XCTUnwrap(loaded).startedAt)
    }

    func testDailyBucketsRoundTrip() throws {
        let buckets = [
            DailyReadingBucket(date: "2026-12-09", seconds: 600, words: 2400, progressionDelta: 0.05),
            DailyReadingBucket(date: "2026-12-10", seconds: 120.5, words: 480, progressionDelta: 0.01),
        ]
        try db.writer.write {
            try DailyReadingBucketCacheRecord(manifestUrl: "m", buckets: buckets).insert($0)
        }
        let loaded = try db.writer.read {
            try DailyReadingBucketCacheRecord.fetchOne($0, key: "m")
        }
        XCTAssertEqual(try XCTUnwrap(loaded).buckets, buckets)
    }

    func testSpeedSamplesRoundTrip() throws {
        let samples = (0..<50).map {
            ReadingSpeedSample(deltaWords: 250, deltaSeconds: 60, timestamp: Double($0))
        }
        try db.writer.write { try ReadingSpeedSampleCacheRecord(samples: samples).insert($0) }
        let loaded = try db.writer.read {
            try ReadingSpeedSampleCacheRecord.fetchOne($0, key: singletonRowID)
        }
        XCTAssertEqual(try XCTUnwrap(loaded).samples, samples)
        XCTAssertEqual(computeCurrentWPM(try XCTUnwrap(loaded).samples), 250)
    }

    func testUserAndStatsRoundTripThroughTheirModels() throws {
        let user = try XCTUnwrap(try Fixture.decode(MeResponse.self, from: "me.json").user)
        let stats = try Fixture.decode(UserStats.self, from: "userdata_stats.json")

        try db.writer.write { database in
            try CachedUserRecord(user: user).insert(database)
            try CachedUserStatsRecord(stats: stats).insert(database)
        }

        let loadedUser = try db.writer.read {
            try CachedUserRecord.fetchOne($0, key: singletonRowID)
        }
        XCTAssertEqual(try XCTUnwrap(loadedUser).user, user)

        let loadedStats = try db.writer.read {
            try CachedUserStatsRecord.fetchOne($0, key: singletonRowID)
        }
        XCTAssertEqual(try XCTUnwrap(loadedStats).stats, stats)
    }

    /// A nil `averageWpm` means "no eligible sample yet", which the stats screen words differently
    /// from a measured zero. Collapsing the two in storage would lose that.
    func testNilAverageWpmStaysNil() throws {
        try db.writer.write { try CachedUserStatsRecord(stats: UserStats()).insert($0) }
        let loaded = try db.writer.read {
            try CachedUserStatsRecord.fetchOne($0, key: singletonRowID)
        }
        XCTAssertNil(try XCTUnwrap(loaded).stats.averageWpm)
    }

    func testLibraryPrefsBlobRoundTrips() throws {
        let prefs = try XCTUnwrap(
            try Fixture.decode(LibraryPrefsResponse.self, from: "userdata_library_prefs.json")
                .libraryPrefs
        )
        try db.writer.write { try CachedLibraryPrefsRecord(prefs: prefs).insert($0) }
        let loaded = try db.writer.read {
            try CachedLibraryPrefsRecord.fetchOne($0, key: singletonRowID)
        }
        XCTAssertEqual(try XCTUnwrap(loaded).prefs, prefs)
    }

    /// Successive offline edits merge into one row rather than queueing, so saving twice must
    /// replace rather than conflict.
    func testPendingPrefsPatchIsASingleRow() throws {
        try db.writer.write { database in
            try PendingLibraryPrefsPatchRecord(patch: ["theme": "dark"]).save(database)
            try PendingLibraryPrefsPatchRecord(
                patch: ["theme": "dark", "accentColor": "#EDDA49"]
            ).save(database)
        }
        let all = try db.writer.read { try PendingLibraryPrefsPatchRecord.fetchAll($0) }
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.patch.count, 2)
        XCTAssertEqual(all.first?.patch["accentColor"], "#EDDA49")
    }

    func testComicProgressionCacheRoundTrips() throws {
        let response = try Fixture.decode(
            ReadingProgressionResponse.self,
            from: "comic_reading_progression.json"
        )
        try db.writer.write {
            try ComicReadingProgressionCacheRecord(manifestUrl: "m", response: response).insert($0)
        }
        let loaded = try db.writer.read {
            try ComicReadingProgressionCacheRecord.fetchOne($0, key: "m")
        }
        XCTAssertEqual(try XCTUnwrap(loaded).response, response)
        XCTAssertEqual(try XCTUnwrap(loaded).response.readingProgression, "rtl")
    }

    func testAniListRecordsRoundTrip() throws {
        let media = AniListMedia(
            id: 12,
            chapters: 207,
            title: AniListTitle(romaji: "Sample", english: nil),
            coverImage: AniListCoverImage(medium: "https://example.test/c.jpg"),
            mediaListEntry: AniListMediaListEntry(
                id: 99,
                status: "CURRENT",
                score: 8.5,
                progress: 40,
                repeatCount: 2,
                startedAt: AniListFuzzyDate(year: 2026, month: 1, day: nil)
            )
        )
        try db.writer.write { database in
            try CachedAniListEntryRecord(media: media).insert(database)
            try PendingAniListPatchRecord(mediaId: 12, patch: ["progress": 41]).insert(database)
        }

        let entry = try db.writer.read { try CachedAniListEntryRecord.fetchOne($0, key: 12) }
        XCTAssertEqual(try XCTUnwrap(entry).media, media)
        XCTAssertEqual(try XCTUnwrap(entry).media.mediaListEntry?.repeatCount, 2)

        let patch = try db.writer.read { try PendingAniListPatchRecord.fetchOne($0, key: 12) }
        XCTAssertEqual(try XCTUnwrap(patch).patch["progress"], 41)
    }

    func testExactPageCountsRoundTripAndKeyUnambiguously() throws {
        let counts = ["chapter-1.xhtml": 12, "chapter-2.xhtml": 9]
        let key = ExactPageCountRecord.key(manifestURL: "m", layoutFingerprint: "w393-h852-s16")
        try db.writer.write {
            try ExactPageCountRecord(cacheKey: key, resourcePageCounts: counts).insert($0)
        }
        let loaded = try db.writer.read { try ExactPageCountRecord.fetchOne($0, key: key) }
        XCTAssertEqual(try XCTUnwrap(loaded).resourcePageCounts, counts)

        // Two books whose names concatenate to the same string must still get distinct keys.
        XCTAssertNotEqual(
            ExactPageCountRecord.key(manifestURL: "ab", layoutFingerprint: "c"),
            ExactPageCountRecord.key(manifestURL: "a", layoutFingerprint: "bc")
        )
    }

    func testSmallScalarRecordsRoundTrip() throws {
        try db.writer.write { database in
            try ExactPercentRecord(manifestUrl: "m", percent: 75.7).insert(database)
            try PageCountCacheRecord(manifestUrl: "m", pageCount: 312).insert(database)
            try WordCountCacheRecord(manifestUrl: "m", wordCount: 98_765, posted: false)
                .insert(database)
        }
        try db.writer.read { database in
            XCTAssertEqual(
                try ExactPercentRecord.fetchOne(database, key: "m")?.percent,
                75.7
            )
            XCTAssertEqual(
                try PageCountCacheRecord.fetchOne(database, key: "m")?.pageCount,
                312
            )
            let word = try XCTUnwrap(try WordCountCacheRecord.fetchOne(database, key: "m"))
            XCTAssertEqual(word.wordCount, 98_765)
            XCTAssertFalse(word.posted, "an unposted count must stay unposted so it is retried")
        }
    }
}
