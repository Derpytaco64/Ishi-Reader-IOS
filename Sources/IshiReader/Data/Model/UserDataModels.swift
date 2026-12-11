import Foundation

// MARK: - Reading position

/// The `locator` is passed through as raw JSON rather than a hand-rolled struct: Ishi-Read stores
/// whatever Locator JSON the writing navigator handed it, and Readium's own toolkit already owns
/// that shape on both platforms. Duplicating it here would only be somewhere for the two to
/// drift apart -- and anything this client failed to model would be dropped on the next save,
/// moving the user's place in the book.
public struct PositionResponse: Codable, Hashable, Sendable {
    public let locator: JSONValue?

    public init(locator: JSONValue? = nil) { self.locator = locator }

    enum CodingKeys: String, CodingKey { case locator }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        locator = try container.optional(.locator)
    }
}

public struct PositionRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let locator: JSONValue

    public init(manifestUrl: String, locator: JSONValue) {
        self.manifestUrl = manifestUrl
        self.locator = locator
    }
}

// MARK: - Library preferences

/// `libraryPrefs` is a freeform per-user JSON blob the server shallow-merges on every POST
/// (theme, accentColor, customShelves, continueReadingDismissed, anilistLinks, and whatever the
/// website adds next). Raw JSON for the same reason as `PositionResponse.locator`: this client
/// reads and patches a handful of keys and must not disturb the rest.
public struct LibraryPrefsResponse: Codable, Hashable, Sendable {
    public let libraryPrefs: JSONValue?

    public init(libraryPrefs: JSONValue? = nil) { self.libraryPrefs = libraryPrefs }

    enum CodingKeys: String, CodingKey { case libraryPrefs }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        libraryPrefs = try container.optional(.libraryPrefs)
    }
}

/// One book's membership in a shelf. `addedAt` is when it joined *this shelf*, distinct from
/// `Book.addedAt`, which is when it was added to the library.
public struct ShelfBookEntry: Codable, Hashable, Sendable {
    public let url: String
    public let addedAt: Double

    public init(url: String, addedAt: Double) {
        self.url = url
        self.addedAt = addedAt
    }
}

/// `customShelves` is stored under library-prefs as a flat array, not an object keyed by id --
/// the array's own order *is* display order, there is no separate ordering field.
public struct CustomShelf: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let icon: String
    public let books: [ShelfBookEntry]

    public init(id: String, name: String, icon: String, books: [ShelfBookEntry] = []) {
        self.id = id
        self.name = name
        self.icon = icon
        self.books = books
    }

    enum CodingKeys: String, CodingKey { case id, name, icon, books }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        icon = try container.decode(String.self, forKey: .icon)
        books = try container.value(.books, or: [])
    }
}

/// One series' link to an AniList media entry, stored under library-prefs' `anilistLinks` key
/// and keyed by a normalised series name (see `Book.aniListSeriesKey`). `syncEnabled` lets a user
/// link a series for manual tracking without opting into automatic chapter-progress pushes.
public struct AniListLink: Codable, Hashable, Sendable {
    public let mediaId: Int
    public let syncEnabled: Bool

    public init(mediaId: Int, syncEnabled: Bool = true) {
        self.mediaId = mediaId
        self.syncEnabled = syncEnabled
    }

    enum CodingKeys: String, CodingKey { case mediaId, syncEnabled }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mediaId = try container.decode(Int.self, forKey: .mediaId)
        syncEnabled = try container.value(.syncEnabled, or: true)
    }
}

// MARK: - Reading time

/// One calendar day's reading within a completed run -- mirrors the server's
/// `DailyReadingBucket.ts`. wpm and percent are derived from seconds/words/progressionDelta at
/// render time rather than stored precomputed.
public struct DailyReadingBucket: Codable, Hashable, Sendable {
    public let date: String
    public let seconds: Double
    public let words: Double
    public let progressionDelta: Double

    public init(
        date: String,
        seconds: Double = 0,
        words: Double = 0,
        progressionDelta: Double = 0
    ) {
        self.date = date
        self.seconds = seconds
        self.words = words
        self.progressionDelta = progressionDelta
    }

    enum CodingKeys: String, CodingKey { case date, seconds, words, progressionDelta }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        seconds = try container.value(.seconds, or: 0)
        words = try container.value(.words, or: 0)
        progressionDelta = try container.value(.progressionDelta, or: 0)
    }
}

/// One archived reading run, created whenever the in-reader timer is reset with "save".
/// `dailyHistory` is optional because entries saved before that field existed have none.
public struct StoredCompletedReadTime: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let seconds: Double
    public let completedAt: Double
    public let dailyHistory: [DailyReadingBucket]?

    public init(
        id: String,
        seconds: Double,
        completedAt: Double,
        dailyHistory: [DailyReadingBucket]? = nil
    ) {
        self.id = id
        self.seconds = seconds
        self.completedAt = completedAt
        self.dailyHistory = dailyHistory
    }

    enum CodingKeys: String, CodingKey { case id, seconds, completedAt, dailyHistory }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        seconds = try container.decode(Double.self, forKey: .seconds)
        completedAt = try container.decode(Double.self, forKey: .completedAt)
        dailyHistory = try container.optional(.dailyHistory)
    }
}

public struct CompletedReadTimesResponse: Codable, Hashable, Sendable {
    public let items: [StoredCompletedReadTime]

    public init(items: [StoredCompletedReadTime] = []) { self.items = items }

    enum CodingKeys: String, CodingKey { case items }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.value(.items, or: [])
    }
}

public struct CompletedReadTimeUpsertRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let item: StoredCompletedReadTime

    public init(manifestUrl: String, item: StoredCompletedReadTime) {
        self.manifestUrl = manifestUrl
        self.item = item
    }
}

/// The live per-book active-seconds counter. Overwritten wholesale on each flush rather than
/// appended to -- readingTime/<bookHash>.json is a single bare number on disk, not an array.
public struct ReadingTimeResponse: Codable, Hashable, Sendable {
    public let seconds: Double?

    public init(seconds: Double? = nil) { self.seconds = seconds }

    enum CodingKeys: String, CodingKey { case seconds }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        seconds = try container.optional(.seconds)
    }
}

public struct ReadingTimeRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let seconds: Double

    public init(manifestUrl: String, seconds: Double) {
        self.manifestUrl = manifestUrl
        self.seconds = seconds
    }
}

public struct DailyReadingHistoryResponse: Codable, Hashable, Sendable {
    public let buckets: [DailyReadingBucket]

    public init(buckets: [DailyReadingBucket] = []) { self.buckets = buckets }

    enum CodingKeys: String, CodingKey { case buckets }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        buckets = try container.value(.buckets, or: [])
    }
}

public struct DailyReadingHistoryRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let buckets: [DailyReadingBucket]

    public init(manifestUrl: String, buckets: [DailyReadingBucket]) {
        self.manifestUrl = manifestUrl
        self.buckets = buckets
    }
}

// MARK: - Listening time

/// One calendar day's listening within a listen-through -- the audiobook counterpart of
/// `DailyReadingBucket`, minus the words/wpm dimension: an audiobook's progress is already exact
/// from the position locator's own totalProgression, so there is no reading-speed estimate to
/// derive.
public struct DailyListeningBucket: Codable, Hashable, Sendable {
    public let date: String
    public let seconds: Double
    public let progressionDelta: Double

    public init(date: String, seconds: Double = 0, progressionDelta: Double = 0) {
        self.date = date
        self.seconds = seconds
        self.progressionDelta = progressionDelta
    }

    enum CodingKeys: String, CodingKey { case date, seconds, progressionDelta }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        seconds = try container.value(.seconds, or: 0)
        progressionDelta = try container.value(.progressionDelta, or: 0)
    }
}

/// Audiobook counterpart to `StoredCompletedReadTime`, deliberately simpler: just when a
/// listen-through started and finished, plus its own day-by-day breakdown.
public struct StoredCompletedListen: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let startedAt: Double
    public let completedAt: Double
    public let dailyHistory: [DailyListeningBucket]?

    public init(
        id: String,
        startedAt: Double,
        completedAt: Double,
        dailyHistory: [DailyListeningBucket]? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.dailyHistory = dailyHistory
    }

    enum CodingKeys: String, CodingKey { case id, startedAt, completedAt, dailyHistory }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        startedAt = try container.decode(Double.self, forKey: .startedAt)
        completedAt = try container.decode(Double.self, forKey: .completedAt)
        dailyHistory = try container.optional(.dailyHistory)
    }
}

public struct CompletedListensResponse: Codable, Hashable, Sendable {
    public let items: [StoredCompletedListen]

    public init(items: [StoredCompletedListen] = []) { self.items = items }

    enum CodingKeys: String, CodingKey { case items }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.value(.items, or: [])
    }
}

public struct CompletedListenUpsertRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let item: StoredCompletedListen

    public init(manifestUrl: String, item: StoredCompletedListen) {
        self.manifestUrl = manifestUrl
        self.item = item
    }
}

/// `accumulatedSeconds` is a lifetime total for the book, never reset on completion (unlike
/// `ReadingTimeResponse`); `startedAt` marks the current listen-through's start and is nil when
/// nothing is in progress.
public struct ListeningTimeData: Codable, Hashable, Sendable {
    public let accumulatedSeconds: Double
    public let startedAt: Double?

    public init(accumulatedSeconds: Double = 0, startedAt: Double? = nil) {
        self.accumulatedSeconds = accumulatedSeconds
        self.startedAt = startedAt
    }

    enum CodingKeys: String, CodingKey { case accumulatedSeconds, startedAt }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accumulatedSeconds = try container.value(.accumulatedSeconds, or: 0)
        startedAt = try container.optional(.startedAt)
    }
}

public struct ListeningTimeResponse: Codable, Hashable, Sendable {
    public let data: ListeningTimeData?

    public init(data: ListeningTimeData? = nil) { self.data = data }

    enum CodingKeys: String, CodingKey { case data }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        data = try container.optional(.data)
    }
}

public struct ListeningTimeRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let accumulatedSeconds: Double
    public let startedAt: Double?

    public init(manifestUrl: String, accumulatedSeconds: Double, startedAt: Double?) {
        self.manifestUrl = manifestUrl
        self.accumulatedSeconds = accumulatedSeconds
        self.startedAt = startedAt
    }

    enum CodingKeys: String, CodingKey { case manifestUrl, accumulatedSeconds, startedAt }

    /// Hand-written, and the one place in this file where it matters. The route validates
    /// `startedAt` as `(startedAt !== null && typeof startedAt !== "number")` -- an *absent* key
    /// is `undefined`, fails both halves, and 400s. Swift's synthesised encoder uses
    /// `encodeIfPresent` for optionals and would omit the key entirely, so every "stopped
    /// listening" flush would be rejected. `encode` (not `encodeIfPresent`) on an Optional emits
    /// an explicit null, which is what the server wants.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(manifestUrl, forKey: .manifestUrl)
        try container.encode(accumulatedSeconds, forKey: .accumulatedSeconds)
        try container.encode(startedAt, forKey: .startedAt)
    }
}

public struct DailyListeningHistoryResponse: Codable, Hashable, Sendable {
    public let buckets: [DailyListeningBucket]

    public init(buckets: [DailyListeningBucket] = []) { self.buckets = buckets }

    enum CodingKeys: String, CodingKey { case buckets }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        buckets = try container.value(.buckets, or: [])
    }
}

public struct DailyListeningHistoryRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let buckets: [DailyListeningBucket]

    public init(manifestUrl: String, buckets: [DailyListeningBucket]) {
        self.manifestUrl = manifestUrl
        self.buckets = buckets
    }
}

// MARK: - Counts and speed

/// Computed once per book (a whitespace-token count of every resource's body text) and persisted
/// forever -- never recomputed once set.
public struct WordCountResponse: Codable, Hashable, Sendable {
    public let wordCount: Double?

    public init(wordCount: Double? = nil) { self.wordCount = wordCount }

    enum CodingKeys: String, CodingKey { case wordCount }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        wordCount = try container.optional(.wordCount)
    }
}

public struct WordCountRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let wordCount: Double

    public init(manifestUrl: String, wordCount: Double) {
        self.manifestUrl = manifestUrl
        self.wordCount = wordCount
    }
}

/// Computed server-side on first request (Thorium Reader's 1024-characters-per-page estimate) and
/// cached forever after. GET only: unlike word count, the client never pushes this value.
public struct PageCountResponse: Codable, Hashable, Sendable {
    public let pageCount: Int?

    public init(pageCount: Int? = nil) { self.pageCount = pageCount }

    enum CodingKeys: String, CodingKey { case pageCount }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pageCount = try container.optional(.pageCount)
    }
}

/// One accepted reading-speed observation between two locator-change events. Global and
/// cross-book, not scoped to a single manifestUrl.
public struct ReadingSpeedSample: Codable, Hashable, Sendable {
    public let deltaWords: Double
    public let deltaSeconds: Double
    public let timestamp: Double

    public init(deltaWords: Double, deltaSeconds: Double, timestamp: Double) {
        self.deltaWords = deltaWords
        self.deltaSeconds = deltaSeconds
        self.timestamp = timestamp
    }
}

public struct ReadingSpeedSamplesResponse: Codable, Hashable, Sendable {
    public let samples: [ReadingSpeedSample]

    public init(samples: [ReadingSpeedSample] = []) { self.samples = samples }

    enum CodingKeys: String, CodingKey { case samples }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        samples = try container.value(.samples, or: [])
    }
}

public struct ReadingSpeedSamplesRequest: Codable, Hashable, Sendable {
    public let samples: [ReadingSpeedSample]

    public init(samples: [ReadingSpeedSample]) { self.samples = samples }
}

// MARK: - Migration

/// Carries one book's progress, annotations and reading time onto a different library entry.
/// Source and destination must resolve to different content hashes; the server rejects a match.
public struct MigrateBookDataRequest: Codable, Hashable, Sendable {
    public let sourceManifestUrl: String
    public let destManifestUrl: String

    public init(sourceManifestUrl: String, destManifestUrl: String) {
        self.sourceManifestUrl = sourceManifestUrl
        self.destManifestUrl = destManifestUrl
    }
}

// MARK: - Stats

/// A whole-library aggregate for the current user, unlike everything else here, which is
/// per-book. Time totals are `Double` (accumulated from per-session floating-point seconds) while
/// the counts are plain integers. A nil `averageWpm` means no eligible reading-speed sample
/// exists yet, not a rate of zero.
public struct UserStats: Codable, Hashable, Sendable {
    public let booksInLibrary: Int
    public let booksStarted: Int
    public let booksFinished: Int
    public let totalReadingSeconds: Double
    public let totalWordsRead: Int
    public let averageWpm: Int?
    public let currentStreakDays: Int
    public let highlightsCount: Int
    public let bookmarksCount: Int
    public let notesCount: Int
    public let audiobooksInLibrary: Int
    public let audiobooksStarted: Int
    public let audiobooksFinished: Int
    public let totalListeningSeconds: Double

    public init(
        booksInLibrary: Int = 0,
        booksStarted: Int = 0,
        booksFinished: Int = 0,
        totalReadingSeconds: Double = 0,
        totalWordsRead: Int = 0,
        averageWpm: Int? = nil,
        currentStreakDays: Int = 0,
        highlightsCount: Int = 0,
        bookmarksCount: Int = 0,
        notesCount: Int = 0,
        audiobooksInLibrary: Int = 0,
        audiobooksStarted: Int = 0,
        audiobooksFinished: Int = 0,
        totalListeningSeconds: Double = 0
    ) {
        self.booksInLibrary = booksInLibrary
        self.booksStarted = booksStarted
        self.booksFinished = booksFinished
        self.totalReadingSeconds = totalReadingSeconds
        self.totalWordsRead = totalWordsRead
        self.averageWpm = averageWpm
        self.currentStreakDays = currentStreakDays
        self.highlightsCount = highlightsCount
        self.bookmarksCount = bookmarksCount
        self.notesCount = notesCount
        self.audiobooksInLibrary = audiobooksInLibrary
        self.audiobooksStarted = audiobooksStarted
        self.audiobooksFinished = audiobooksFinished
        self.totalListeningSeconds = totalListeningSeconds
    }

    enum CodingKeys: String, CodingKey {
        case booksInLibrary, booksStarted, booksFinished, totalReadingSeconds, totalWordsRead
        case averageWpm, currentStreakDays, highlightsCount, bookmarksCount, notesCount
        case audiobooksInLibrary, audiobooksStarted, audiobooksFinished, totalListeningSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        booksInLibrary = try container.value(.booksInLibrary, or: 0)
        booksStarted = try container.value(.booksStarted, or: 0)
        booksFinished = try container.value(.booksFinished, or: 0)
        totalReadingSeconds = try container.value(.totalReadingSeconds, or: 0)
        totalWordsRead = try container.value(.totalWordsRead, or: 0)
        averageWpm = try container.optional(.averageWpm)
        currentStreakDays = try container.value(.currentStreakDays, or: 0)
        highlightsCount = try container.value(.highlightsCount, or: 0)
        bookmarksCount = try container.value(.bookmarksCount, or: 0)
        notesCount = try container.value(.notesCount, or: 0)
        audiobooksInLibrary = try container.value(.audiobooksInLibrary, or: 0)
        audiobooksStarted = try container.value(.audiobooksStarted, or: 0)
        audiobooksFinished = try container.value(.audiobooksFinished, or: 0)
        totalListeningSeconds = try container.value(.totalListeningSeconds, or: 0)
    }
}

/// A fixed 7-row window of the last local calendar days (oldest first), each day's reading and
/// listening time split by book type for the stats page's stacked graph.
public struct WeeklyBookTypeDay: Codable, Hashable, Sendable {
    public let date: String
    public let epubSeconds: Double
    public let comicSeconds: Double
    public let audiobookSeconds: Double

    public init(
        date: String,
        epubSeconds: Double = 0,
        comicSeconds: Double = 0,
        audiobookSeconds: Double = 0
    ) {
        self.date = date
        self.epubSeconds = epubSeconds
        self.comicSeconds = comicSeconds
        self.audiobookSeconds = audiobookSeconds
    }

    enum CodingKeys: String, CodingKey { case date, epubSeconds, comicSeconds, audiobookSeconds }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(String.self, forKey: .date)
        epubSeconds = try container.value(.epubSeconds, or: 0)
        comicSeconds = try container.value(.comicSeconds, or: 0)
        audiobookSeconds = try container.value(.audiobookSeconds, or: 0)
    }
}

public struct WeeklyBookTypeStats: Codable, Hashable, Sendable {
    public let days: [WeeklyBookTypeDay]

    public init(days: [WeeklyBookTypeDay] = []) { self.days = days }

    enum CodingKeys: String, CodingKey { case days }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        days = try container.value(.days, or: [])
    }
}

// MARK: - Comic metadata

/// CBZ-only. `readingProgression` is nil and `bookmarks` empty for a non-comic book, because the
/// bundled Go manifest server never reads ComicInfo.xml itself. `chapterNumber` is parsed
/// server-side out of each bookmark's "Chapter N - Title" string and is nil when no number could
/// be found in that particular title.
public struct CBZPageBookmark: Codable, Hashable, Sendable {
    public let pageIndex: Int
    public let title: String
    public let chapterNumber: Int?

    public init(pageIndex: Int, title: String, chapterNumber: Int? = nil) {
        self.pageIndex = pageIndex
        self.title = title
        self.chapterNumber = chapterNumber
    }

    enum CodingKeys: String, CodingKey { case pageIndex, title, chapterNumber }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pageIndex = try container.decode(Int.self, forKey: .pageIndex)
        title = try container.decode(String.self, forKey: .title)
        chapterNumber = try container.optional(.chapterNumber)
    }
}

/// `readingProgression` mirrors the server's field but is not consumed: reading direction is
/// user-set only (matching Android). `bookmarks` is the sole source for the comic chapter TOC.
public struct ReadingProgressionResponse: Codable, Hashable, Sendable {
    public let readingProgression: String?
    public let bookmarks: [CBZPageBookmark]

    public init(readingProgression: String? = nil, bookmarks: [CBZPageBookmark] = []) {
        self.readingProgression = readingProgression
        self.bookmarks = bookmarks
    }

    enum CodingKeys: String, CodingKey { case readingProgression, bookmarks }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        readingProgression = try container.optional(.readingProgression)
        bookmarks = try container.value(.bookmarks, or: [])
    }
}
