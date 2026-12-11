import Foundation

/// The endpoint catalogue: every route under Ishi-Read's `src/app/api/` that this client needs.
///
/// Ports `ApiService.kt`. Retrofit could declare the method, path, query and body in annotations
/// and generate the rest; here each route is a static function that builds an `Endpoint`, which
/// keeps one list of every route the app touches and makes the URL-building rules testable
/// without a server.
///
/// Omitted deliberately, with the admin panel: everything under `api/admin/`, and the
/// `api/settings/` routes other than the two login-screen appearance values, which are readable
/// without a session. See PORT_PLAN.md ("Deliberately out of scope").
public enum IshiAPI {

    // MARK: - Auth

    public static func login(username: String, password: String) throws -> Endpoint {
        try .json(.post, "api/auth/login", body: LoginRequest(username: username, password: password))
    }

    public static func logout() -> Endpoint {
        Endpoint(.post, "api/auth/logout")
    }

    public static func me() -> Endpoint {
        Endpoint(.get, "api/auth/me")
    }

    /// Public and unauthenticated -- the login picker needs it before any session exists.
    public static func publicUsers() -> Endpoint {
        Endpoint(.get, "api/auth/users")
    }

    public static func setupPassword(userId: String, password: String) throws -> Endpoint {
        try .json(
            .post,
            "api/auth/setup-password",
            body: SetupPasswordRequest(userId: userId, password: password)
        )
    }

    /// `image` is a data URL, matching what the website's own uploader sends.
    public static func uploadAvatar(dataURL: String) throws -> Endpoint {
        try .json(.post, "api/auth/avatar", body: AvatarUploadRequest(image: dataURL))
    }

    public static func updateProfile(name: String) throws -> Endpoint {
        try .json(.post, "api/auth/profile", body: UpdateProfileRequest(name: name))
    }

    public static func changePassword(current: String, new: String) throws -> Endpoint {
        try .json(
            .post,
            "api/auth/change-password",
            body: ChangePasswordRequest(currentPassword: current, newPassword: new)
        )
    }

    // MARK: - Login screen appearance

    public static func loginAccentColor() -> Endpoint {
        Endpoint(.get, "api/settings/login-accent-color")
    }

    public static func loginThemeMode() -> Endpoint {
        Endpoint(.get, "api/settings/login-theme-mode")
    }

    // MARK: - Library

    public static func books() -> Endpoint {
        Endpoint(.get, "api/books")
    }

    /// Clears the server's in-memory manifest cache so the next GET re-resolves every book's
    /// title, author and cover from scratch.
    public static func clearManifestCache() -> Endpoint {
        Endpoint(.delete, "api/books")
    }

    /// The raw publication file, for the Readium navigator to open as a local asset. Sent through
    /// `APIClient.download` so it streams to disk instead of into memory.
    public static func downloadBook(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/books/download", query: ["manifestUrl": manifestURL])
    }

    /// CBZ-only chapter metadata the bundled Go manifest server cannot provide, since it never
    /// parses ComicInfo.xml. Empty for anything that is not a comic.
    public static func readingProgression(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/books/reading-progression", query: ["manifestUrl": manifestURL])
    }

    // MARK: - Position

    public static func position(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/position", query: ["manifestUrl": manifestURL])
    }

    public static func setPosition(manifestURL: String, locator: JSONValue) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/position",
            body: PositionRequest(manifestUrl: manifestURL, locator: locator)
        )
    }

    // MARK: - Library preferences

    public static func libraryPrefs() -> Endpoint {
        Endpoint(.get, "api/userdata/library-prefs")
    }

    /// The server shallow-merges the top level rather than overwriting, so a patch must carry
    /// only the keys being changed -- sending the whole blob back would clobber keys the website
    /// owns.
    public static func patchLibraryPrefs(_ patch: [String: JSONValue]) throws -> Endpoint {
        try .json(.post, "api/userdata/library-prefs", body: patch)
    }

    // MARK: - Annotations

    // All three are upsert-by-id: the same POST creates and edits. DELETE takes the id as a query
    // parameter, not a path component.

    public static func highlights(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/highlights", query: ["manifestUrl": manifestURL])
    }

    public static func upsertHighlight(
        manifestURL: String,
        item: StoredHighlight
    ) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/highlights",
            body: HighlightUpsertRequest(manifestUrl: manifestURL, item: item)
        )
    }

    public static func deleteHighlight(manifestURL: String, id: String) -> Endpoint {
        Endpoint(.delete, "api/userdata/highlights", query: ["manifestUrl": manifestURL, "id": id])
    }

    public static func bookmarks(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/bookmarks", query: ["manifestUrl": manifestURL])
    }

    public static func upsertBookmark(manifestURL: String, item: StoredBookmark) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/bookmarks",
            body: BookmarkUpsertRequest(manifestUrl: manifestURL, item: item)
        )
    }

    public static func deleteBookmark(manifestURL: String, id: String) -> Endpoint {
        Endpoint(.delete, "api/userdata/bookmarks", query: ["manifestUrl": manifestURL, "id": id])
    }

    public static func notes(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/notes", query: ["manifestUrl": manifestURL])
    }

    public static func upsertNote(manifestURL: String, item: StoredNote) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/notes",
            body: NoteUpsertRequest(manifestUrl: manifestURL, item: item)
        )
    }

    public static func deleteNote(manifestURL: String, id: String) -> Endpoint {
        Endpoint(.delete, "api/userdata/notes", query: ["manifestUrl": manifestURL, "id": id])
    }

    // MARK: - Reading time

    public static func completedReadTimes(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/completedReadTimes", query: ["manifestUrl": manifestURL])
    }

    public static func upsertCompletedReadTime(
        manifestURL: String,
        item: StoredCompletedReadTime
    ) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/completedReadTimes",
            body: CompletedReadTimeUpsertRequest(manifestUrl: manifestURL, item: item)
        )
    }

    public static func deleteCompletedReadTime(manifestURL: String, id: String) -> Endpoint {
        Endpoint(
            .delete,
            "api/userdata/completedReadTimes",
            query: ["manifestUrl": manifestURL, "id": id]
        )
    }

    /// A whole-file overwrite, not an append: readingTime is a single number on disk.
    public static func readingTime(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/readingTime", query: ["manifestUrl": manifestURL])
    }

    public static func setReadingTime(manifestURL: String, seconds: Double) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/readingTime",
            body: ReadingTimeRequest(manifestUrl: manifestURL, seconds: seconds)
        )
    }

    public static func dailyReadingHistory(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/dailyReadingHistory", query: ["manifestUrl": manifestURL])
    }

    public static func setDailyReadingHistory(
        manifestURL: String,
        buckets: [DailyReadingBucket]
    ) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/dailyReadingHistory",
            body: DailyReadingHistoryRequest(manifestUrl: manifestURL, buckets: buckets)
        )
    }

    // MARK: - Listening time

    public static func listeningTime(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/listeningTime", query: ["manifestUrl": manifestURL])
    }

    /// `startedAt` goes out as an explicit null when nothing is in progress -- the route rejects
    /// an absent key. See `ListeningTimeRequest.encode(to:)`.
    public static func setListeningTime(
        manifestURL: String,
        accumulatedSeconds: Double,
        startedAt: Double?
    ) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/listeningTime",
            body: ListeningTimeRequest(
                manifestUrl: manifestURL,
                accumulatedSeconds: accumulatedSeconds,
                startedAt: startedAt
            )
        )
    }

    public static func completedListens(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/completedListens", query: ["manifestUrl": manifestURL])
    }

    public static func upsertCompletedListen(
        manifestURL: String,
        item: StoredCompletedListen
    ) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/completedListens",
            body: CompletedListenUpsertRequest(manifestUrl: manifestURL, item: item)
        )
    }

    public static func deleteCompletedListen(manifestURL: String, id: String) -> Endpoint {
        Endpoint(
            .delete,
            "api/userdata/completedListens",
            query: ["manifestUrl": manifestURL, "id": id]
        )
    }

    public static func dailyListeningHistory(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/dailyListeningHistory", query: ["manifestUrl": manifestURL])
    }

    public static func setDailyListeningHistory(
        manifestURL: String,
        buckets: [DailyListeningBucket]
    ) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/dailyListeningHistory",
            body: DailyListeningHistoryRequest(manifestUrl: manifestURL, buckets: buckets)
        )
    }

    // MARK: - Counts and speed

    public static func wordCount(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/wordCount", query: ["manifestUrl": manifestURL])
    }

    public static func setWordCount(manifestURL: String, wordCount: Double) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/wordCount",
            body: WordCountRequest(manifestUrl: manifestURL, wordCount: wordCount)
        )
    }

    /// GET only. Unlike word count the client never pushes this -- the server computes it on a
    /// cache miss and caches it forever.
    public static func pageCount(manifestURL: String) -> Endpoint {
        Endpoint(.get, "api/userdata/pageCount", query: ["manifestUrl": manifestURL])
    }

    /// Global per-user buffer with no manifestUrl -- it carries the live WPM estimate across book
    /// switches.
    public static func readingSpeedSamples() -> Endpoint {
        Endpoint(.get, "api/userdata/readingSpeedSamples")
    }

    public static func setReadingSpeedSamples(_ samples: [ReadingSpeedSample]) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/readingSpeedSamples",
            body: ReadingSpeedSamplesRequest(samples: samples)
        )
    }

    // MARK: - Stats

    public static func stats() -> Endpoint {
        Endpoint(.get, "api/userdata/stats")
    }

    /// Offset 0 is the current week; each step below 0 pages back another 7 days. The server
    /// clamps it so it can never go past the current week.
    public static func weeklyStats(offset: Int = 0) -> Endpoint {
        Endpoint(.get, "api/userdata/stats/weekly", query: ["offset": String(offset)])
    }

    public static func migrateBookData(from source: String, to destination: String) throws -> Endpoint {
        try .json(
            .post,
            "api/userdata/migrateBookData",
            body: MigrateBookDataRequest(sourceManifestUrl: source, destManifestUrl: destination)
        )
    }

    // MARK: - AniList

    /// Not admin-gated: any signed-in user needs it to connect their own account. A nil `url` in
    /// the response means the instance has no AniList app registered.
    public static func aniListAuthorizeURL() -> Endpoint {
        Endpoint(.get, "api/auth/anilist/authorize-url")
    }

    /// Completes the PIN flow: exchanges the code the user pasted from AniList's own /oauth/pin
    /// page for a token, stored server-side against this session's user.
    public static func exchangeAniListCode(_ code: String) throws -> Endpoint {
        try .json(.post, "api/auth/anilist/exchange", body: AniListExchangeRequest(code: code))
    }

    public static func disconnectAniList() -> Endpoint {
        Endpoint(.post, "api/auth/anilist/disconnect")
    }

    /// Manga and one-shots only -- the server applies its own format filter.
    public static func searchAniList(query: String) -> Endpoint {
        Endpoint(.get, "api/anilist/search", query: ["query": query])
    }

    public static func aniListEntry(mediaId: Int) -> Endpoint {
        Endpoint(.get, "api/anilist/list-entry", query: ["mediaId": String(mediaId)])
    }

    /// A presence-based patch: only the keys actually present are touched, an omitted key means
    /// "leave this alone" and an explicit null clears it. Build the patch from the fields that
    /// actually changed.
    public static func saveAniListEntry(_ patch: [String: JSONValue]) throws -> Endpoint {
        try .json(.post, "api/anilist/list-entry", body: patch)
    }
}
