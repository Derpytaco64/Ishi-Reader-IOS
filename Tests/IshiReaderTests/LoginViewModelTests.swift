import XCTest
@testable import IshiReader

/// The login flow's decisions, driven through the real repository and a stubbed transport.
///
/// Three of these encode judgements that are easy to reverse by accident and expensive to get
/// wrong: an empty password is valid, an unreachable server with a prior session lets the user in,
/// and a 401 from a server that *did* answer does not.
@MainActor
final class LoginViewModelTests: XCTestCase {

    private var defaults: UserDefaults!
    private var preferences: AppPreferences!
    private var api: APIClient!
    private var model: LoginViewModel!

    private static let guest = #"{"user":{"id":"u1","username":"Guest","name":"Guest"}}"#
    private static let users = """
    {"users":[{"id":"u1","username":"Guest","name":"Guest"},
              {"id":"u2","username":"other","name":"Other"}]}
    """

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()

        // An isolated defaults domain: these tests write serverURL and wasLoggedIn, and leaking
        // that into the shared domain would make them order-dependent.
        let suite = "LoginViewModelTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        preferences = AppPreferences(defaults: defaults)

        api = try await makeStubbedAPIClient()
        model = LoginViewModel(
            preferences: preferences,
            api: api,
            auth: AuthRepository(api: api, database: try IshiDatabase.inMemory())
        )
    }

    override func tearDown() {
        StubURLProtocol.reset()
        model = nil
        api = nil
        preferences = nil
        defaults = nil
        super.tearDown()
    }

    private func routeAppearance(
        into routes: [String: Result<(status: Int, body: String), Error>]
    ) -> [String: Result<(status: Int, body: String), Error>] {
        var all = routes
        all["/api/settings/login-accent-color"] = StubURLProtocol.status(403, #"{"error":"Forbidden"}"#)
        all["/api/settings/login-theme-mode"] = StubURLProtocol.status(403, #"{"error":"Forbidden"}"#)
        return all
    }

    // MARK: - Connecting

    func testAnEmptyServerURLIsRejectedWithoutARequest() async {
        model.serverURL = "   "
        await model.connect()
        XCTAssertEqual(model.connectError, "Server URL is required")
        XCTAssertTrue(StubURLProtocol.received.isEmpty)
    }

    func testAnUnparseableServerURLIsNotSaved() async {
        model.serverURL = "not a server"
        await model.connect()
        XCTAssertNotNil(model.connectError)
        XCTAssertNil(preferences.serverURL, "a typo must not become the auto-connect value")
        XCTAssertEqual(model.stage, .server)
    }

    /// A live session cookie means the login screen should never be seen at all.
    func testAnExistingSessionGoesStraightIn() async {
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.ok(Self.guest)])
        model.serverURL = "ishi.example.test"

        await model.connect()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertFalse(model.enteredOffline)
        XCTAssertTrue(preferences.wasLoggedIn)
        XCTAssertEqual(preferences.serverURL, "ishi.example.test")
    }

    /// A reachable server that says no is a real logged-out state: the picker, not offline entry.
    func testAnExpiredSessionLandsOnThePicker() async {
        StubURLProtocol.route(routeAppearance(into: [
            "/api/auth/me": StubURLProtocol.status(401, #"{"error":"Unauthorized"}"#),
            "/api/auth/users": StubURLProtocol.ok(Self.users),
        ]))
        model.serverURL = "ishi.example.test"

        await model.connect()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.stage, .pick)
        XCTAssertEqual(model.users.count, 2)
    }

    /// Offline entry, the whole point of the cached library. An unreachable server plus a prior
    /// session lets the user at their downloaded books instead of blocking on connectivity.
    func testUnreachableServerWithAPriorSessionEntersOffline() async {
        preferences.wasLoggedIn = true
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.unreachable()])
        model.serverURL = "ishi.example.test"

        await model.connect()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(model.enteredOffline, "the user has to be told this is a cached library")
    }

    /// A cached user is an unreachable server too, and Android cannot tell the two apart here --
    /// it reports a stale entry as a normal sign-in and never shows the offline notice.
    func testAStaleCachedUserIsReportedAsOfflineNotAsSignedIn() async throws {
        // One repository, primed with a real fetch so it has a cached user, then cut off. This is
        // a cold start after the app has been used here before.
        let auth = AuthRepository(api: api, database: try IshiDatabase.inMemory())
        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.ok(Self.guest)])
        _ = try await auth.fetchCurrentUser()

        StubURLProtocol.route(["/api/auth/me": StubURLProtocol.unreachable()])
        let cold = LoginViewModel(preferences: preferences, api: api, auth: auth)
        cold.serverURL = "ishi.example.test"
        await cold.connect()

        XCTAssertTrue(cold.isSignedIn)
        XCTAssertTrue(
            cold.enteredOffline,
            "a cached user means the cookie was never checked, so this is an offline entry"
        )
    }

    /// A first launch with no connectivity has nothing to show, so it must not pretend to sign in.
    func testUnreachableServerWithNoPriorSessionDoesNotEnterOffline() async {
        StubURLProtocol.route(routeAppearance(into: [
            "/api/auth/me": StubURLProtocol.unreachable(),
            "/api/auth/users": StubURLProtocol.unreachable(),
        ]))
        model.serverURL = "ishi.example.test"

        await model.connect()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.stage, .server)
        XCTAssertNotNil(model.connectError)
    }

    /// The instance's own login colours are best effort: a 403 (the guest account's answer for
    /// these routes) must not stop the picker appearing.
    func testAppearanceFailuresDoNotBlockThePicker() async {
        StubURLProtocol.route(routeAppearance(into: [
            "/api/auth/me": StubURLProtocol.status(401, "{}"),
            "/api/auth/users": StubURLProtocol.ok(Self.users),
        ]))
        model.serverURL = "ishi.example.test"

        await model.connect()
        XCTAssertEqual(model.stage, .pick)
        XCTAssertNil(model.accentColor)
        XCTAssertEqual(model.themeMode, .dark, "the default stands when the server has no opinion")
    }

    func testServerSuppliedAppearanceIsApplied() async {
        var routes: [String: Result<(status: Int, body: String), Error>] = [
            "/api/auth/me": StubURLProtocol.status(401, "{}"),
            "/api/auth/users": StubURLProtocol.ok(Self.users),
        ]
        routes["/api/settings/login-accent-color"] =
            StubURLProtocol.ok("{\"loginAccentColor\":\"#EDDA49\"}")
        routes["/api/settings/login-theme-mode"] =
            StubURLProtocol.ok(#"{"loginThemeMode":"light"}"#)
        StubURLProtocol.route(routes)
        model.serverURL = "ishi.example.test"

        await model.connect()
        XCTAssertEqual(model.accentColor, "#EDDA49")
        XCTAssertEqual(model.themeMode, .light)
    }

    // MARK: - Stage navigation

    func testChangeServerKeepsTheTypedURL() async {
        StubURLProtocol.route(routeAppearance(into: [
            "/api/auth/me": StubURLProtocol.status(401, "{}"),
            "/api/auth/users": StubURLProtocol.ok(Self.users),
        ]))
        model.serverURL = "ishi.example.test"
        await model.connect()
        XCTAssertEqual(model.stage, .pick)

        model.changeServer()
        XCTAssertEqual(model.stage, .server)
        XCTAssertEqual(model.serverURL, "ishi.example.test", "a small correction must not mean retyping")
        XCTAssertTrue(model.users.isEmpty)
    }

    func testSelectingAnAccountClearsAnyPreviousError() async {
        let user = PublicUser(id: "u1", username: "Guest")
        model.select(user)
        XCTAssertEqual(model.stage, .password)
        XCTAssertEqual(model.selectedUser, user)

        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.status(401, #"{"error":"Invalid"}"#)
        ])
        await model.submitLogin()
        XCTAssertNotNil(model.error)

        model.select(user)
        XCTAssertNil(model.error, "a stale error must not follow the user into a fresh attempt")
        XCTAssertEqual(model.password, "")
    }

    func testBackToPickerClearsTheTypedPassword() {
        model.select(PublicUser(id: "u1", username: "Guest"))
        model.password = "typed"
        model.backToPicker()
        XCTAssertEqual(model.stage, .pick)
        XCTAssertEqual(model.password, "")
        XCTAssertNil(model.selectedUser)
    }

    // MARK: - Signing in

    /// The judgement most likely to be "fixed" into a bug by someone adding an obvious-looking
    /// validation guard: an account with no password signs in with the field left blank, so an
    /// empty password must reach the server.
    func testAnEmptyPasswordIsSubmitted() async {
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.ok(#"{"ok":true}"#),
            "/api/auth/me": StubURLProtocol.ok(Self.guest),
        ])
        model.select(PublicUser(id: "u1", username: "Guest"))
        model.password = ""

        await model.submitLogin()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(
            StubURLProtocol.received.contains { $0.url?.path == "/api/auth/login" },
            "the request must actually be sent, not short-circuited by a blank-field guard"
        )
    }

    func testNeedsPasswordSetupMovesToTheSetupStage() async {
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.ok(#"{"needsPasswordSetup":true,"userId":"u1"}"#)
        ])
        model.select(PublicUser(id: "u1", username: "Guest"))
        model.password = "chosen"

        await model.submitLogin()
        XCTAssertEqual(model.stage, .setup)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertEqual(model.password, "", "the typed value is re-entered deliberately in setup")
    }

    func testALockoutProducesAWhenNotJustALater() async {
        let deadline = Date().addingTimeInterval(600).timeIntervalSince1970 * 1000
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.status(
                401,
                "{\"error\":\"Account locked\",\"lockedUntil\":\(deadline)}"
            )
        ])
        model.select(PublicUser(id: "u1", username: "Guest"))

        await model.submitLogin()
        XCTAssertEqual(model.error, "Account locked")
        XCTAssertNotNil(model.lockoutMessage)
        XCTAssertTrue(try! XCTUnwrap(model.lockoutMessage).hasPrefix("Try again after "))
    }

    /// A deadline already in the past is not worth showing -- the user can just try again.
    func testAnExpiredLockoutShowsNoDeadline() async {
        let past = Date().addingTimeInterval(-600).timeIntervalSince1970 * 1000
        StubURLProtocol.route([
            "/api/auth/login": StubURLProtocol.status(
                401,
                "{\"error\":\"Account locked\",\"lockedUntil\":\(past)}"
            )
        ])
        model.select(PublicUser(id: "u1", username: "Guest"))

        await model.submitLogin()
        XCTAssertNil(model.lockoutMessage)
    }

    // MARK: - First-time password setup

    func testSetupRejectsAShortPasswordWithoutASendingRequest() async {
        model.select(PublicUser(id: "u1", username: "Guest"))
        model.password = "short"
        model.confirmPassword = "short"

        await model.submitSetup()
        XCTAssertEqual(model.error, "Password must be at least 8 characters")
        XCTAssertFalse(
            StubURLProtocol.received.contains { $0.url?.path == "/api/auth/setup-password" }
        )
    }

    func testSetupRejectsMismatchedPasswords() async {
        model.select(PublicUser(id: "u1", username: "Guest"))
        model.password = "longenough"
        model.confirmPassword = "longenouh"

        await model.submitSetup()
        XCTAssertEqual(model.error, "Passwords don't match")
    }

    func testSetupSignsInOnSuccess() async {
        StubURLProtocol.route([
            "/api/auth/setup-password": StubURLProtocol.ok(#"{"ok":true}"#),
            "/api/auth/me": StubURLProtocol.ok(Self.guest),
        ])
        model.select(PublicUser(id: "u1", username: "Guest"))
        model.password = "longenough"
        model.confirmPassword = "longenough"

        await model.submitSetup()
        XCTAssertTrue(model.isSignedIn)
        XCTAssertTrue(preferences.wasLoggedIn)
    }

    /// A server that still reports the account as password-less after a successful-looking write
    /// means the write did not take. Saying nothing would look like the button did nothing.
    func testSetupThatDidNotTakeReportsSomething() async {
        StubURLProtocol.route([
            "/api/auth/setup-password": StubURLProtocol.ok(
                #"{"needsPasswordSetup":true,"userId":"u1"}"#
            )
        ])
        model.select(PublicUser(id: "u1", username: "Guest"))
        model.password = "longenough"
        model.confirmPassword = "longenough"

        await model.submitSetup()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNotNil(model.error)
    }

    // MARK: - Avatars

    func testAvatarURLsAreMadeAbsolute() async {
        StubURLProtocol.route(routeAppearance(into: [
            "/api/auth/me": StubURLProtocol.status(401, "{}"),
            "/api/auth/users": StubURLProtocol.ok(
                #"{"users":[{"id":"u1","username":"Guest","avatarUrl":"/api/users/abc/avatar?v=1"}]}"#
            ),
        ]))
        model.serverURL = "ishi.example.test"
        await model.connect()

        let user = try! XCTUnwrap(model.users.first)
        XCTAssertEqual(
            model.avatarURL(for: user)?.absoluteString,
            "https://ishi.example.test/api/users/abc/avatar?v=1"
        )
    }

    func testAnAccountWithNoAvatarHasNoURL() {
        XCTAssertNil(model.avatarURL(for: PublicUser(id: "u1", username: "Guest")))
    }
}
