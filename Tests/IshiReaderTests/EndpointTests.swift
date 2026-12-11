import XCTest
@testable import IshiReader

/// URL building is the part of the network layer that can be wrong without anything crashing:
/// the request still goes out, the server still answers, and the answer is for the wrong book.
final class EndpointTests: XCTestCase {

    private let base = URL(string: "https://ishi.example.test")!

    func testPathIsJoinedToTheBase() throws {
        let url = try XCTUnwrap(IshiAPI.books().url(relativeTo: base))
        XCTAssertEqual(url.absoluteString, "https://ishi.example.test/api/books")
    }

    func testTrailingSlashOnTheBaseDoesNotDoubleUp() throws {
        let slashed = URL(string: "https://ishi.example.test/")!
        let url = try XCTUnwrap(IshiAPI.books().url(relativeTo: slashed))
        XCTAssertEqual(url.absoluteString, "https://ishi.example.test/api/books")
    }

    func testPortIsPreserved() throws {
        let lan = URL(string: "https://192.168.1.23:15080")!
        let url = try XCTUnwrap(IshiAPI.me().url(relativeTo: lan))
        XCTAssertEqual(url.absoluteString, "https://192.168.1.23:15080/api/auth/me")
    }

    /// Sorted so a given endpoint always produces the same URL. Without it a two-parameter
    /// DELETE would build a different string run to run and these assertions could not exist.
    func testQueryParametersAreSortedByName() throws {
        let url = try XCTUnwrap(
            IshiAPI.deleteNote(manifestURL: "https://m.test/x.json", id: "abc")
                .url(relativeTo: base)
        )
        XCTAssertEqual(
            url.absoluteString,
            "https://ishi.example.test/api/userdata/notes?id=abc&manifestUrl=https%3A%2F%2Fm.test%2Fx.json"
        )
    }

    /// The reason query values are encoded strictly rather than through `URLComponents`.
    ///
    /// Every userdata route is keyed by `manifestUrl`, and those URLs embed a base64-encoded
    /// filesystem path. Base64's alphabet includes `+` and `=`. Next.js reads the parameter with
    /// `URLSearchParams`, which decodes a bare `+` as a space -- so a book whose path encoded
    /// with a `+` would hash to a different identity and silently lose its position, highlights
    /// and reading time. `URLComponents.queryItems` leaves `+` and `=` alone; this does not.
    func testBase64ManifestURLsAreFullyPercentEncoded() throws {
        let manifest = "https://readium.example.test/webpub/a+b/c=d/manifest.json"
        let url = try XCTUnwrap(IshiAPI.position(manifestURL: manifest).url(relativeTo: base))

        XCTAssertTrue(url.absoluteString.contains("a%2Bb"), "a literal + must be encoded")
        XCTAssertTrue(url.absoluteString.contains("c%3Dd"), "a literal = must be encoded")
        XCTAssertFalse(url.absoluteString.contains("a+b"))

        // And the server gets back exactly what was put in.
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let value = try XCTUnwrap(components.queryItems?.first { $0.name == "manifestUrl" }?.value)
        XCTAssertEqual(value, manifest)
    }

    func testAmpersandsInASearchQueryCannotSplitTheURL() throws {
        let url = try XCTUnwrap(
            IshiAPI.searchAniList(query: "witch hat & atelier").url(relativeTo: base)
        )
        XCTAssertTrue(url.absoluteString.hasSuffix("?query=witch%20hat%20%26%20atelier"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.count, 1)
    }

    func testNonASCIISearchQueries() throws {
        let url = try XCTUnwrap(IshiAPI.searchAniList(query: "\u{9B3C}\u{6EC5}").url(relativeTo: base))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.first?.value, "\u{9B3C}\u{6EC5}")
    }

    // MARK: - Methods and bodies

    func testMethodsMatchTheServerRoutes() {
        XCTAssertEqual(IshiAPI.books().method, .get)
        XCTAssertEqual(IshiAPI.clearManifestCache().method, .delete)
        XCTAssertEqual(IshiAPI.logout().method, .post)
        XCTAssertEqual(IshiAPI.deleteHighlight(manifestURL: "m", id: "i").method, .delete)
        XCTAssertEqual(IshiAPI.disconnectAniList().method, .post)
    }

    /// `/api/books` is the one path where the method alone decides between reading the library
    /// and clearing the server's manifest cache.
    func testBooksAndCacheClearShareAPathAndDifferOnlyByMethod() {
        XCTAssertEqual(IshiAPI.books().path, IshiAPI.clearManifestCache().path)
        XCTAssertNotEqual(IshiAPI.books().method, IshiAPI.clearManifestCache().method)
    }

    func testGetsCarryNoBody() {
        XCTAssertNil(IshiAPI.books().body)
        XCTAssertNil(IshiAPI.position(manifestURL: "m").body)
        XCTAssertNil(IshiAPI.deleteNote(manifestURL: "m", id: "i").body)
    }

    func testLoginBodyIsJSON() throws {
        let endpoint = try IshiAPI.login(username: "Guest", password: "secret")
        let body = try XCTUnwrap(endpoint.body)
        let decoded = try IshiJSON.decode(LoginRequest.self, from: body)
        XCTAssertEqual(decoded.username, "Guest")
        XCTAssertEqual(decoded.password, "secret")
    }

    /// A delete identifies the item by query parameter, not by path component -- a `/notes/<id>`
    /// route does not exist.
    func testDeletesIdentifyTheItemByQueryNotPath() {
        let endpoint = IshiAPI.deleteBookmark(manifestURL: "m", id: "bookmark-1")
        XCTAssertEqual(endpoint.path, "api/userdata/bookmarks")
        XCTAssertEqual(endpoint.query["id"], "bookmark-1")
    }

    /// Offset 0 is the current week and negative values page backwards. Sent as a string because
    /// that is all a query parameter can be; the minus sign must survive encoding.
    func testWeeklyStatsOffsetIsSignedAndSurvivesEncoding() throws {
        XCTAssertEqual(IshiAPI.weeklyStats().query["offset"], "0")
        let url = try XCTUnwrap(IshiAPI.weeklyStats(offset: -3).url(relativeTo: base))
        XCTAssertTrue(url.absoluteString.hasSuffix("offset=-3"), url.absoluteString)
    }

    /// Both are POSTs to paths that differ only in tree, and both the per-user connect flow and
    /// the search live under a different prefix than the rest. Easy to transpose, so pinned.
    func testAniListPaths() {
        XCTAssertEqual(IshiAPI.aniListAuthorizeURL().path, "api/auth/anilist/authorize-url")
        XCTAssertEqual(IshiAPI.disconnectAniList().path, "api/auth/anilist/disconnect")
        XCTAssertEqual(IshiAPI.searchAniList(query: "x").path, "api/anilist/search")
        XCTAssertEqual(IshiAPI.aniListEntry(mediaId: 1).path, "api/anilist/list-entry")
    }

    func testNoPathHasALeadingSlash() {
        // A leading slash would produce "//api/..." once joined to the base.
        let endpoints: [Endpoint] = [
            IshiAPI.books(),
            IshiAPI.me(),
            IshiAPI.publicUsers(),
            IshiAPI.stats(),
            IshiAPI.weeklyStats(),
            IshiAPI.libraryPrefs(),
            IshiAPI.readingSpeedSamples(),
            IshiAPI.loginAccentColor(),
            IshiAPI.loginThemeMode(),
            IshiAPI.notes(manifestURL: "m"),
            IshiAPI.highlights(manifestURL: "m"),
            IshiAPI.bookmarks(manifestURL: "m"),
            IshiAPI.position(manifestURL: "m"),
            IshiAPI.pageCount(manifestURL: "m"),
            IshiAPI.wordCount(manifestURL: "m"),
            IshiAPI.readingTime(manifestURL: "m"),
            IshiAPI.listeningTime(manifestURL: "m"),
            IshiAPI.completedListens(manifestURL: "m"),
            IshiAPI.completedReadTimes(manifestURL: "m"),
            IshiAPI.dailyReadingHistory(manifestURL: "m"),
            IshiAPI.dailyListeningHistory(manifestURL: "m"),
            IshiAPI.readingProgression(manifestURL: "m"),
            IshiAPI.downloadBook(manifestURL: "m"),
        ]
        for endpoint in endpoints {
            XCTAssertFalse(endpoint.path.hasPrefix("/"), endpoint.path)
            XCTAssertTrue(endpoint.path.hasPrefix("api/"), endpoint.path)
        }
    }
}
