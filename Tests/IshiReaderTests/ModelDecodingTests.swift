import XCTest
@testable import IshiReader

/// Decodes every scrubbed capture in `Tests/Fixtures` through the real models.
///
/// This is the whole point of having captured them. The models were written from the Android
/// client and the server's TypeScript, which agree on paper; what they do not tell you is which
/// keys the running server actually omits. `/api/auth/users` strips three of `PublicUser`'s
/// fields, `rendition` is simply absent on a plain EPUB, and several routes answer with an error
/// body where a shape was expected. Each of those would be a crash on first launch and none of
/// them is visible in the source.
final class ModelDecodingTests: XCTestCase {

    // MARK: - Auth

    func testLoginResponse() throws {
        let response = try Fixture.decode(LoginResponse.self, from: "login.json")
        XCTAssertEqual(response.ok, true)
        XCTAssertNil(response.error)
        XCTAssertNil(response.lockedUntil)
    }

    func testMeResponse() throws {
        let response = try Fixture.decode(MeResponse.self, from: "me.json")
        let user = try XCTUnwrap(response.user)
        XCTAssertEqual(user.username, "user842")
        XCTAssertEqual(user.name, "Test User 17")
        XCTAssertFalse(user.isAdmin)
        XCTAssertFalse(user.anilistConnected)
        // Explicitly null in the capture, which must read the same as absent.
        XCTAssertNil(user.anilistScoreFormat)
        XCTAssertEqual(user.displayName, "Test User 17")
    }

    /// The login picker's first request, and the one that proves the hand-written decoders earn
    /// their keep: this route strips `isAdmin`, `needsPasswordSetup` and `anilistConnected`
    /// entirely, so a synthesised `Codable` would throw `keyNotFound` before the app ever drew a
    /// screen.
    func testPublicUsersResponseToleratesStrippedFields() throws {
        let response = try Fixture.decode(PublicUsersResponse.self, from: "auth_users.json")
        XCTAssertEqual(response.users.count, 5)
        for user in response.users {
            XCTAssertFalse(user.isAdmin, "absent isAdmin must default to false")
            XCTAssertFalse(user.needsPasswordSetup)
            XCTAssertFalse(user.anilistConnected)
            XCTAssertFalse(user.username.isEmpty)
        }
        XCTAssertEqual(response.users.first?.avatarUrl, "/api/users/87e3037be99c/avatar?v=1")
    }

    func testLoginAppearanceSettings() throws {
        let accent = try Fixture.decode(
            LoginAccentColorField.self,
            from: "settings_login_accent_color.json"
        )
        XCTAssertEqual(accent.loginAccentColor, "#EDDA49")

        let theme = try Fixture.decode(
            LoginThemeModeField.self,
            from: "settings_login_theme_mode.json"
        )
        XCTAssertEqual(ThemeMode.fromKey(theme.loginThemeMode), .dark)
    }

    // MARK: - Library

    func testBooksResponse() throws {
        let response = try Fixture.decode(BooksResponse.self, from: "books.json")
        XCTAssertFalse(response.books.isEmpty)

        // `rendition` is omitted outright for a plain EPUB rather than sent as null.
        let epub = try XCTUnwrap(response.books.first)
        XCTAssertNil(epub.rendition)
        XCTAssertFalse(epub.isAudiobook)
        XCTAssertFalse(epub.isComic)
        XCTAssertEqual(epub.narrators, [])
        XCTAssertEqual(epub.tags.count, 9)
        // addedAt is a fractional epoch-millisecond value, not an integer.
        XCTAssertEqual(try XCTUnwrap(epub.addedAt), 1792043090364.5405, accuracy: 0.0001)

        let audiobook = try XCTUnwrap(response.books.first { $0.isAudiobook })
        XCTAssertEqual(audiobook.rendition, "Audiobook")
        XCTAssertEqual(audiobook.narrators, ["Test User 3"])
        XCTAssertEqual(try XCTUnwrap(audiobook.duration), 73606.424, accuracy: 0.0001)
        XCTAssertEqual(audiobook.series?.name, "Sample Series 6")
        XCTAssertEqual(audiobook.series?.position, 8)

        let comic = try XCTUnwrap(response.books.first { $0.isComic })
        XCTAssertFalse(comic.isAudiobook)
        XCTAssertNil(comic.duration)
    }

    /// `/api/books` hands back a route for the website's own reader; everything downstream needs
    /// the manifest URL buried inside it.
    func testManifestURLIsDecodedOutOfTheReaderRoute() throws {
        let response = try Fixture.decode(BooksResponse.self, from: "books.json")
        let book = try XCTUnwrap(response.books.first)
        XCTAssertEqual(
            book.manifestURL,
            "https://readium.example.test/webpub/ca0ea842dd3bc7c28d971bc5/manifest.json"
        )
    }

    /// Kotlin's `substringAfter` returns the whole receiver when the delimiter is missing. A URL
    /// that is already a bare manifest URL has to survive unchanged rather than become "".
    func testManifestURLPassesThroughAnUnprefixedURL() {
        let book = Book(
            title: "t",
            author: "a",
            cover: "/c.jpg",
            url: "https://readium.example.test/webpub/abc/manifest.json"
        )
        XCTAssertEqual(book.manifestURL, "https://readium.example.test/webpub/abc/manifest.json")
    }

    func testAniListSeriesKeyFallsBackToTheManifestURL() {
        let standalone = Book(
            title: "t",
            author: "a",
            cover: "/c.jpg",
            url: "/read/manifest/https%3A%2F%2Fexample.test%2Fm.json"
        )
        XCTAssertEqual(standalone.aniListSeriesKey, "https://example.test/m.json")

        let inSeries = Book(
            title: "t",
            author: "a",
            cover: "/c.jpg",
            url: "/read/manifest/https%3A%2F%2Fexample.test%2Fm.json",
            series: BookSeries(name: "  Sample Series 6 ", position: 2)
        )
        XCTAssertEqual(inSeries.aniListSeriesKey, "sample series 6")
    }

    func testClearedManifestCacheResponse() throws {
        let decoded = try IshiJSON.decode(
            ClearedManifestCacheResponse.self,
            from: Data(#"{"clearedCount":504}"#.utf8)
        )
        XCTAssertEqual(decoded.clearedCount, 504)
    }

    // MARK: - Annotations

    func testHighlightsResponse() throws {
        let response = try Fixture.decode(HighlightsResponse.self, from: "userdata_highlights.json")
        let highlight = try XCTUnwrap(response.items.first)
        XCTAssertEqual(highlight.color, "yellow")
        XCTAssertEqual(highlight.chapterTitle, "Chapter 3")
        XCTAssertEqual(highlight.createdAt, 1765000000000.123, accuracy: 0.0001)
        XCTAssertEqual(highlight.highlightedText, "the lights of the city finally appeared")
        // The locator keeps keys no model here declares -- cssSelector and partialCfi are the
        // website's, and dropping them would move the highlight when it is next saved.
        XCTAssertEqual(
            highlight.locator?["locations"]?["cssSelector"]?.stringValue,
            "body > section > p:nth-child(12)"
        )
        XCTAssertEqual(highlight.locator?["locations"]?["partialCfi"]?.stringValue,
                       "/4/2[chap03]/10/1:0")
        XCTAssertEqual(highlight.locator?["locations"]?["position"]?.intValue, 42)
    }

    func testBookmarksResponse() throws {
        let response = try Fixture.decode(BookmarksResponse.self, from: "userdata_bookmarks.json")
        let bookmark = try XCTUnwrap(response.items.first)
        XCTAssertEqual(bookmark.chapterTitle, "Chapter 5")
        XCTAssertEqual(bookmark.createdAt, 1765000111000.456, accuracy: 0.0001)
        // `progression: 0` arrives as an integer; a progression reader must accept both forms.
        XCTAssertEqual(bookmark.locator?["locations"]?["progression"]?.doubleValue, 0)
        XCTAssertEqual(
            bookmark.locator?["locations"]?["totalProgression"]?.doubleValue,
            0.3104
        )
    }

    func testNotesResponse() throws {
        let response = try Fixture.decode(NotesResponse.self, from: "userdata_notes.json")
        let note = try XCTUnwrap(response.items.first)
        XCTAssertTrue(note.text.contains("**Markdown** is preserved verbatim."))
        XCTAssertEqual(note.createdAt, 1765000222000.789, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(note.updatedAt), 1765000333000.012, accuracy: 0.0001)
        XCTAssertEqual(note.highlightedText, "a passage worth remembering")
    }

    // MARK: - Positions and preferences

    func testPositionResponse() throws {
        let response = try Fixture.decode(PositionResponse.self, from: "userdata_position.json")
        let locator = try XCTUnwrap(response.locator)
        XCTAssertEqual(locator["type"]?.stringValue, "audio/mp4")
        XCTAssertEqual(locator["locations"]?["fragments"]?[0]?.stringValue, "t=0")
        XCTAssertEqual(progressionFromLocator(locator), 0)
        // 0 progression is "not started", which the dial renders as no progress at all.
        XCTAssertNil(percentFromLocator(locator))
    }

    /// Both an unread book and an unread audiobook answer `{"locator": null}`, which has to read
    /// as "no position" rather than fail.
    func testPositionResponseWithNullLocator() throws {
        for name in ["audio_position.json", "comic_position.json"] {
            let response = try Fixture.decode(PositionResponse.self, from: name)
            XCTAssertNil(response.locator, "\(name) should decode to a nil locator")
            XCTAssertNil(progressionFromLocator(response.locator))
        }
    }

    func testLibraryPrefsResponse() throws {
        let response = try Fixture.decode(
            LibraryPrefsResponse.self,
            from: "userdata_library_prefs.json"
        )
        let prefs = try XCTUnwrap(response.libraryPrefs)
        XCTAssertEqual(prefs["theme"]?.stringValue, "dark")
        XCTAssertEqual(prefs["accentColor"]?.stringValue, "#c6ed35")
        XCTAssertEqual(prefs["shelfPrefs"]?["myLibrary"]?.boolValue, false)

        // Recorded deliberately: this blob was written by the *website*, and its cover-size key
        // holds a pixel width while both mobile clients write one of "small"/"medium"/"large".
        // The two clients do not interoperate on this field. Android decodes the whole prefs
        // object through one struct and `runCatching`s the failure, so a numeric coverSize there
        // silently resets theme and accent colour too; the iOS repository must read each key
        // independently so one website-written value cannot take the others down with it.
        XCTAssertEqual(prefs["coverSize"]?.intValue, 172)
        XCTAssertNil(prefs["coverSize"]?.stringValue)
        XCTAssertEqual(CoverSize.fromKey(prefs["coverSize"]?.stringValue), .medium)
    }

    // MARK: - Times and counts

    func testReadingTimeResponseWithNullSeconds() throws {
        let response = try Fixture.decode(ReadingTimeResponse.self, from: "userdata_readingTime.json")
        XCTAssertNil(response.seconds)
    }

    func testWordCountResponseWithNullCount() throws {
        let response = try Fixture.decode(WordCountResponse.self, from: "userdata_wordCount.json")
        XCTAssertNil(response.wordCount)
    }

    /// Zero is a real answer here, not a missing one: the server computes and caches the estimate
    /// on first request, and an unopened book genuinely has none yet.
    func testPageCountResponse() throws {
        let response = try Fixture.decode(PageCountResponse.self, from: "userdata_pageCount.json")
        XCTAssertEqual(response.pageCount, 0)
    }

    func testListeningTimeResponseWithNullData() throws {
        let response = try Fixture.decode(ListeningTimeResponse.self, from: "audio_listeningTime.json")
        XCTAssertNil(response.data)
    }

    func testEmptyCollectionResponses() throws {
        XCTAssertEqual(
            try Fixture.decode(CompletedReadTimesResponse.self,
                               from: "userdata_completedReadTimes.json").items,
            []
        )
        XCTAssertEqual(
            try Fixture.decode(CompletedListensResponse.self,
                               from: "audio_completedListens.json").items,
            []
        )
        XCTAssertEqual(
            try Fixture.decode(DailyReadingHistoryResponse.self,
                               from: "userdata_dailyReadingHistory.json").buckets,
            []
        )
        XCTAssertEqual(
            try Fixture.decode(DailyListeningHistoryResponse.self,
                               from: "audio_dailyListeningHistory.json").buckets,
            []
        )
        XCTAssertEqual(
            try Fixture.decode(ReadingSpeedSamplesResponse.self,
                               from: "userdata_readingSpeedSamples.json").samples,
            []
        )
    }

    // MARK: - Stats

    func testUserStats() throws {
        let stats = try Fixture.decode(UserStats.self, from: "userdata_stats.json")
        XCTAssertEqual(stats.booksInLibrary, 480)
        XCTAssertEqual(stats.audiobooksInLibrary, 24)
        XCTAssertEqual(stats.audiobooksStarted, 3)
        XCTAssertEqual(stats.totalReadingSeconds, 68)
        XCTAssertEqual(stats.totalListeningSeconds, 34)
        // An integer 0 where the model declares Double has to widen rather than throw.
        XCTAssertEqual(stats.totalWordsRead, 0)
        // 0 here is the server's own value, distinct from the nil that means "no sample yet".
        XCTAssertEqual(stats.averageWpm, 0)
    }

    func testWeeklyStatsIsAlwaysSevenDaysOldestFirst() throws {
        let weekly = try Fixture.decode(WeeklyBookTypeStats.self, from: "userdata_stats_weekly.json")
        XCTAssertEqual(weekly.days.count, 7)
        XCTAssertEqual(weekly.days.map(\.date), weekly.days.map(\.date).sorted())
        XCTAssertEqual(weekly.days.last(where: { $0.audiobookSeconds > 0 })?.date, "2026-12-10")
    }

    // MARK: - Comics

    func testComicReadingProgression() throws {
        let response = try Fixture.decode(
            ReadingProgressionResponse.self,
            from: "comic_reading_progression.json"
        )
        XCTAssertEqual(response.readingProgression, "rtl")
        XCTAssertFalse(response.bookmarks.isEmpty)
        // chapterNumber is null when the server could not parse a number out of the title.
        XCTAssertNil(response.bookmarks.first?.chapterNumber)
        XCTAssertEqual(response.bookmarks.first?.pageIndex, 4)
        XCTAssertEqual(response.bookmarks.dropFirst().first?.chapterNumber, 1)
    }

    // MARK: - AniList

    func testAniListAuthorizeURL() throws {
        // The captured value is a scrubber artifact (its URL rule rewrote the field), so only the
        // shape is meaningful here.
        let response = try Fixture.decode(
            AniListAuthorizeUrlResponse.self,
            from: "anilist_authorize_url.json"
        )
        XCTAssertNotNil(response.url)
    }

    /// AniList calls the re-read counter `repeat`, which is a Swift keyword. The property is
    /// renamed and the wire name preserved by a CodingKey -- so this guards the mapping, not the
    /// model.
    func testAniListEntryKeepsTheRepeatWireName() throws {
        let json = """
        {"id":12,"status":"CURRENT","score":8.5,"progress":40,"repeat":2,
         "startedAt":{"year":2026,"month":1,"day":null},"completedAt":null}
        """
        let entry = try IshiJSON.decode(AniListMediaListEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.repeatCount, 2)
        XCTAssertEqual(entry.progress, 40)
        XCTAssertEqual(entry.score, 8.5)
        XCTAssertEqual(entry.startedAt?.year, 2026)
        XCTAssertNil(entry.startedAt?.day)
        XCTAssertNil(entry.completedAt)

        let reencoded = try IshiJSON.encode(entry)
        let text = String(decoding: reencoded, as: UTF8.self)
        XCTAssertTrue(text.contains("\"repeat\":2"), "wire name must stay `repeat`: \(text)")
        XCTAssertFalse(text.contains("repeatCount"))
    }

    // MARK: - Error bodies

    /// Several routes are admin-only, and the guest account these captures came from gets a 403
    /// with this body. The admin panel is out of scope for iOS, so the only thing worth asserting
    /// is that the shared error shape decodes -- `APIClient` reads it to build a message.
    func testErrorBodies() throws {
        let forbidden = [
            "admin_users.json",
            "settings_anilist.json",
            "settings_book_folder.json",
            "settings_readium_port.json",
            "settings_readium_url.json",
            "settings_user_data_folder.json",
        ]
        for name in forbidden {
            let body = try Fixture.decode(APIErrorBody.self, from: name)
            XCTAssertEqual(body.error, "Forbidden", "\(name)")
        }

        let missingParam = [
            "books_reading-progression.json",
            "userdata_completedListens.json",
            "userdata_dailyListeningHistory.json",
            "userdata_listeningTime.json",
        ]
        for name in missingParam {
            let body = try Fixture.decode(APIErrorBody.self, from: name)
            XCTAssertEqual(body.error, "manifestUrl parameter is required", "\(name)")
        }
    }

    /// Not modelled on purpose: the Readium Web Publication manifest is parsed by Readium's own
    /// toolkit, which owns that schema on both platforms. Captured anyway so the navigator work
    /// in Phase 4 has a real one to test against, and asserted here only as well-formed JSON with
    /// the handful of members the library screen reads before Readium is involved.
    func testReadiumManifestIsWellFormedJSON() throws {
        let manifest = try Fixture.decode(JSONValue.self, from: "readium_manifest.json")
        XCTAssertNotNil(manifest["metadata"])
        XCTAssertNotNil(manifest["readingOrder"]?.arrayValue)
        XCTAssertFalse(try XCTUnwrap(manifest["readingOrder"]?.arrayValue).isEmpty)
    }
}
