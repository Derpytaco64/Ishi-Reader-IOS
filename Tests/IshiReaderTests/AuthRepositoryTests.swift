import XCTest
import GRDB
@testable import IshiReader

/// Signing in, through the real `APIClient` and a real in-memory database.
///
/// The login flow is where the server's shapes are least obvious, and two of its branches are
/// easy to get wrong in ways that lock a user out of their own instance: an account with no
/// password yet, and the difference between "your session expired" and "your phone has no
/// signal".
final class AuthRepositoryTests: XCTestCase {

    private var database: IshiDatabase!
    private var repository: AuthRepository!
    private var api: APIClient!

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        database = try IshiDatabase.inMemory()
        api = try await makeStubbedAPIClient()
        repository = AuthRepository(api: api, database: database)
    }

    override func tearDown() {
        StubURLProtocol.reset()
        repository = nil
        api = nil
        database = nil
        super.tearDown()
    }

    private static let guest = #"{"user":{"id":"u1","username":"Guest","name":"Guest"}}"#

    // MARK: - The account picker

    /// The one request made before any session exists, against the real stripped shape.
    func testListPublicUsers() async throws {
        let body = String(decoding: try Fixture.data("auth_users.json"), as: UTF8.self)
        StubURLProtocol.route(["/api/auth/users": StubURLProtocol.ok(body)])

        let users = try await repository.listPublicUsers()
        XCTAssertEqual(users.count, 5)
        XCTAssertFalse(users[0].isAdmin)
    }

    // MARK: - Login

    func testSuccessfulLoginReadsBackTheUser() async throws {
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.ok(#"{"ok":true}"#),
            "/api/auth/me": StubURLProtocol.ok(Self.guest),
        ])

        guard case .loggedIn(let user) = await repository.login(username: "Guest", password: "pw")
        else { return XCTFail("expected loggedIn") }
        XCTAssertEqual(user.username, "Guest")

        // The read-back is what populates the offline cache, so it has to have happened.
        let cached = try await repository.cachedUser()
        XCTAssertEqual(cached?.username, "Guest")
    }

    /// The branch most likely to be missed. An account with no password yet answers with
    /// **200** and `needsPasswordSetup`, not an error status, so a client that checks the status
    /// code first reads it as a successful login with no user and strands that account.
    func testNeedsPasswordSetupArrivesAsASuccessStatus() async throws {
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.ok(#"{"needsPasswordSetup":true,"userId":"u9"}"#)
        ])

        guard case .needsPasswordSetup(let userId) =
            await repository.login(username: "Fresh", password: "chosen")
        else { return XCTFail("expected needsPasswordSetup") }
        XCTAssertEqual(userId, "u9")
    }

    /// The companion case, and the reason the login form must allow an empty password: an account
    /// with no password signs in by leaving the field blank, and the server answers `ok` for that.
    func testBlankPasswordSignsIntoAPasswordlessAccount() async throws {
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.ok(#"{"ok":true}"#),
            "/api/auth/me": StubURLProtocol.ok(Self.guest),
        ])

        guard case .loggedIn = await repository.login(username: "Fresh", password: "")
        else { return XCTFail("an empty password must be submittable") }
    }

    func testWrongPasswordSurfacesTheServersMessage() async throws {
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.status(401, #"{"error":"Invalid username or password"}"#)
        ])

        guard case .failed(let message, let lockedUntil) =
            await repository.login(username: "Guest", password: "wrong")
        else { return XCTFail("expected failed") }
        XCTAssertEqual(message, "Invalid username or password")
        XCTAssertNil(lockedUntil)
    }

    /// `lockedUntil` rides in the body of the 401. Carrying it through is the difference between
    /// telling someone "try again later" and telling them when.
    func testLockoutCarriesItsDeadline() async throws {
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.status(
                401,
                #"{"error":"Account locked due to too many failed attempts. Try again later.","lockedUntil":1765000222000.789}"#
            )
        ])

        guard case .failed(let message, let lockedUntil) =
            await repository.login(username: "Guest", password: "wrong")
        else { return XCTFail("expected failed") }
        XCTAssertTrue(message.contains("locked"))
        XCTAssertEqual(try XCTUnwrap(lockedUntil), 1765000222000.789, accuracy: 0.001)
    }

    /// An unreachable server during login is a failure, not an offline sign-in: there is no
    /// session to fall back on.
    func testLoginWithAnUnreachableServerFails() async throws {
        StubURLProtocol.route(["/api/auth/login": StubURLProtocol.unreachable()])

        guard case .failed = await repository.login(username: "Guest", password: "pw")
        else { return XCTFail("expected failed") }
    }

    /// A login that succeeds but whose cookie does not stick would otherwise land the user on an
    /// empty library with no explanation.
    func testLoginThatCannotReadBackTheUserReportsAFailure() async throws {
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.ok(#"{"ok":true}"#),
            "/api/auth/me": StubURLProtocol.status(401, #"{"error":"Unauthorized"}"#),
        ])

        guard case .failed = await repository.login(username: "Guest", password: "pw")
        else { return XCTFail("expected failed") }
    }

    func testSetupPasswordSignsIn() async throws {
        StubURLProtocol.route([
            "/api/auth/setup-password": StubURLProtocol.ok(#"{"ok":true}"#),
            "/api/auth/me": StubURLProtocol.ok(Self.guest),
        ])

        guard case .loggedIn(let user) =
            await repository.setupPassword(userId: "u9", password: "chosen")
        else { return XCTFail("expected loggedIn") }
        XCTAssertEqual(user.id, "u1")
    }

    func testSetupPasswordRejectionSurfacesTheServersMessage() async throws {
        StubURLProtocol.route([
            "/api/auth/setup-password": StubURLProtocol.status(
                400,
                #"{"error":"Password must be at least 8 characters"}"#
            )
        ])

        guard case .failed(let message, _) =
            await repository.setupPassword(userId: "u9", password: "short")
        else { return XCTFail("expected failed") }
        XCTAssertEqual(message, "Password must be at least 8 characters")
    }

    // MARK: - Who is signed in

    func testFetchCurrentUserCachesOnSuccess() async throws {
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.ok(Self.guest)])

        let current = try await repository.fetchCurrentUser()
        XCTAssertEqual(current.user.username, "Guest")
        XCTAssertFalse(current.isStale)
        let cachedUsername = try await repository.cachedUser()?.username
        XCTAssertEqual(cachedUsername, "Guest")
    }

    /// The server answered. Whatever it said, the user is logged out -- and must be sent to the
    /// login screen rather than into a cached library.
    func testServerSayingNoIsNotSignedIn() async throws {
        StubURLProtocol.route([
            "/api/auth/me": StubURLProtocol.status(401, #"{"error":"Unauthorized"}"#)
        ])

        do {
            _ = try await repository.fetchCurrentUser()
            XCTFail("expected notSignedIn")
        } catch AuthError.notSignedIn {
            // expected
        }
    }

    /// A 200 with `{"user":null}` is the same statement as a 401, and the route does answer that
    /// way.
    func testANullUserIsAlsoNotSignedIn() async throws {
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.ok(#"{"user":null}"#)])

        do {
            _ = try await repository.fetchCurrentUser()
            XCTFail("expected notSignedIn")
        } catch AuthError.notSignedIn {
            // expected
        }
    }

    /// The hinge the whole offline story hangs on: an unreachable server returns the cached user,
    /// flagged stale, so a train journey does not look like a logged-out session.
    func testUnreachableServerFallsBackToTheCachedUser() async throws {
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.ok(Self.guest)])
        _ = try await repository.fetchCurrentUser()

        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.unreachable()])
        let current = try await repository.fetchCurrentUser()
        XCTAssertEqual(current.user.username, "Guest")
        XCTAssertTrue(current.isStale, "a cached user must be reported as stale, not as live")
    }

    /// With nothing ever cached -- a first launch with no connectivity -- there is no user to
    /// show, and that has to surface as the network problem it is rather than as a logout.
    func testUnreachableServerWithNoCacheFails() async throws {
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.unreachable()])

        do {
            _ = try await repository.fetchCurrentUser()
            XCTFail("expected a failure")
        } catch let error as APIError {
            XCTAssertTrue(error.isUnreachable)
        }
    }

    // MARK: - Logout

    /// Android leaves the cached user in place on logout. Clearing it is deliberate: after a
    /// deliberate sign-out, an offline cold start should show nobody rather than the name of
    /// whoever used the app last.
    func testLogoutClearsTheCachedUser() async throws {
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.ok(Self.guest)])
        _ = try await repository.fetchCurrentUser()
        let cachedBeforeLogout = try await repository.cachedUser()
        XCTAssertNotNil(cachedBeforeLogout)

        StubURLProtocol.route(["/api/auth/logout": StubURLProtocol.ok("{}")])
        await repository.logout()
        let cachedAfterLogout = try await repository.cachedUser()
        XCTAssertNil(cachedAfterLogout)
    }

    /// A server that cannot be reached must not trap the user in a signed-in state.
    func testLogoutStillClearsLocallyWhenTheServerIsUnreachable() async throws {
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.ok(Self.guest)])
        _ = try await repository.fetchCurrentUser()

        StubURLProtocol.route(["/api/auth/logout": StubURLProtocol.unreachable()])
        await repository.logout()
        let cachedAfterOfflineLogout = try await repository.cachedUser()
        XCTAssertNil(cachedAfterOfflineLogout)
    }

    // MARK: - Profile

    func testUpdateProfileRefreshesTheCache() async throws {
        StubURLProtocol.route([
            "/api/auth/profile": StubURLProtocol.ok(
                #"{"user":{"id":"u1","username":"Guest","name":"New Name"}}"#
            )
        ])

        let user = try await repository.updateProfile(name: "New Name")
        XCTAssertEqual(user.name, "New Name")
        let cachedName = try await repository.cachedUser()?.name
        XCTAssertEqual(cachedName, "New Name")
    }

    /// Avatar, profile and password are the three routes whose validation wording is the whole
    /// point -- "too large", "too short", "wrong current password". A status code would not tell
    /// the user what to fix.
    func testProfileValidationMessagesReachTheCaller() async throws {
        StubURLProtocol.route([
            "/api/auth/change-password": StubURLProtocol.status(
                400,
                #"{"error":"Current password is incorrect"}"#
            )
        ])

        do {
            try await repository.changePassword(current: "wrong", new: "whatever")
            XCTFail("expected a failure")
        } catch let error as APIError {
            XCTAssertEqual(error.errorDescription, "Current password is incorrect")
        }
    }

    // MARK: - Login screen appearance

    func testLoginAppearanceIsReadFromTheServer() async throws {
        StubURLProtocol.route([
            "/api/settings/login-accent-color": StubURLProtocol.ok(##"{"loginAccentColor":"#EDDA49"}"##),
            "/api/settings/login-theme-mode": StubURLProtocol.ok(#"{"loginThemeMode":"light"}"#),
        ])

        let accent = try await repository.loginAccentColor()
        XCTAssertEqual(accent, "#EDDA49")
        let theme = try await repository.loginThemeMode()
        XCTAssertEqual(theme, .light)
    }
}
