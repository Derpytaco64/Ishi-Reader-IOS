import XCTest
@testable import IshiReader

/// Ishi-Read authenticates with an httpOnly `ishi_session` cookie, not a bearer token, so staying
/// signed in between launches comes down entirely to whether Foundation persists that cookie.
///
/// The Android client needed a hand-written `PersistentCookieJar` because OkHttp ships no cookie
/// store at all. `HTTPCookieStorage` is one, and it writes any cookie carrying an expiry to the
/// app container. That claim is the thing worth testing: if the cookie were treated as
/// session-only, the app would appear to work for a whole debugging session and then silently
/// sign the user out on every cold start -- the exact kind of defect that passes CI unnoticed.
final class SessionCookieTests: XCTestCase {

    /// The real header, as /api/auth/login sets it: httpOnly, SameSite=Lax, path /, 30-day
    /// Max-Age.
    private let setCookie =
        "ishi_session=abc123def456; Path=/; HttpOnly; SameSite=Lax; Max-Age=2592000"

    private let serverURL = URL(string: "https://ishi.example.test")!

    private func parsed() throws -> HTTPCookie {
        let cookies = HTTPCookie.cookies(
            withResponseHeaderFields: ["Set-Cookie": setCookie],
            for: serverURL
        )
        return try XCTUnwrap(cookies.first, "the login Set-Cookie header did not parse")
    }

    func testTheSessionCookieParses() throws {
        let cookie = try parsed()
        XCTAssertEqual(cookie.name, "ishi_session")
        XCTAssertEqual(cookie.value, "abc123def456")
        XCTAssertEqual(cookie.path, "/")
        XCTAssertTrue(cookie.isHTTPOnly)
    }

    /// The crux. A cookie with no expiry is discarded when the process ends; this one carries
    /// `Max-Age=2592000`, so Foundation must treat it as persistent and give it a date roughly
    /// 30 days out.
    func testTheSessionCookieIsPersistentNotSessionOnly() throws {
        let cookie = try parsed()
        XCTAssertFalse(
            cookie.isSessionOnly,
            "Max-Age=2592000 must make this a stored cookie, or every cold start signs the user out"
        )

        let expires = try XCTUnwrap(cookie.expiresDate)
        let days = expires.timeIntervalSinceNow / 86_400
        XCTAssertEqual(days, 30, accuracy: 1)
    }

    func testStorageRoundTripsAndDeletesTheCookie() throws {
        let storage = HTTPCookieStorage.shared
        let cookie = try parsed()

        // Start from a known state: another test, or a previous run in the same simulator, may
        // have left one behind.
        storage.cookies(for: serverURL)?.forEach(storage.deleteCookie)

        storage.setCookie(cookie)
        let stored = try XCTUnwrap(storage.cookies(for: serverURL))
        XCTAssertEqual(stored.first { $0.name == "ishi_session" }?.value, "abc123def456")

        storage.deleteCookie(cookie)
        XCTAssertNil(
            storage.cookies(for: serverURL)?.first { $0.name == "ishi_session" },
            "a logout has to actually remove the session cookie"
        )
    }

    /// `APIClient.clearSession` is what runs after a logout and after a 401. If it missed, a dead
    /// session would be replayed on every launch and the user could never get back to the login
    /// screen.
    func testClearSessionRemovesTheCookieForTheConfiguredServer() async throws {
        let storage = HTTPCookieStorage.shared
        storage.cookies(for: serverURL)?.forEach(storage.deleteCookie)
        storage.setCookie(try parsed())

        let configuration = URLSessionConfiguration.ephemeral
        let client = APIClient(cookieStorage: storage, configuration: configuration)
        try await client.configure(serverURL: serverURL.absoluteString)
        await client.clearSession()

        XCTAssertNil(storage.cookies(for: serverURL)?.first { $0.name == "ishi_session" })
    }

    /// Cookies are scoped per host, so signing into one instance must not touch another's
    /// session -- someone running a LAN instance and a remote one is the case to protect.
    func testCookiesForOneServerDoNotLeakToAnother() throws {
        let storage = HTTPCookieStorage.shared
        let other = URL(string: "https://other.example.test")!
        storage.cookies(for: serverURL)?.forEach(storage.deleteCookie)
        storage.cookies(for: other)?.forEach(storage.deleteCookie)

        storage.setCookie(try parsed())
        XCTAssertNil(storage.cookies(for: other)?.first { $0.name == "ishi_session" })

        storage.cookies(for: serverURL)?.forEach(storage.deleteCookie)
    }
}
