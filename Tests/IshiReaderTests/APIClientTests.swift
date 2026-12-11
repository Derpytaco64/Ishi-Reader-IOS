import XCTest
@testable import IshiReader

final class APIClientTests: XCTestCase {

    private var client: APIClient!

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        client = APIClient(cookieStorage: .shared, configuration: configuration)
    }

    override func tearDown() {
        StubURLProtocol.reset()
        client = nil
        super.tearDown()
    }

    private func respond(
        status: Int,
        body: String,
        headers: [String: String] = ["Content-Type": "application/json"]
    ) {
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            return .success((response, Data(body.utf8)))
        }
    }

    // MARK: - Configuration

    func testCallingBeforeConfiguringIsAnError() async {
        do {
            _ = try await client.send(IshiAPI.books(), as: BooksResponse.self)
            XCTFail("expected notConfigured")
        } catch APIError.notConfigured {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testConfigureRejectsNonsense() async {
        do {
            try await client.configure(serverURL: "not a server")
            // "not a server" has no scheme, so https is prefixed and the space makes it invalid.
            XCTFail("expected invalidServerURL")
        } catch APIError.invalidServerURL {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
        let isConfigured = await client.isConfigured
        XCTAssertFalse(isConfigured)
    }

    /// Lets a server-relative `avatarUrl` or `cover` path become something loadable.
    func testAbsoluteURLForAServerPath() async throws {
        try await client.configure(serverURL: "ishi.example.test")
        let url = await client.absoluteURL(forServerPath: "/api/covers/abc.jpg")
        XCTAssertEqual(url?.absoluteString, "https://ishi.example.test/api/covers/abc.jpg")

        let noSlash = await client.absoluteURL(forServerPath: "api/covers/abc.jpg")
        XCTAssertEqual(noSlash?.absoluteString, "https://ishi.example.test/api/covers/abc.jpg")
    }

    // MARK: - Success

    func testDecodesASuccessfulResponse() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 200, body: #"{"user":{"id":"u1","username":"Guest"}}"#)

        let response = try await client.send(IshiAPI.me(), as: MeResponse.self)
        XCTAssertEqual(response.user?.username, "Guest")
        XCTAssertFalse(try XCTUnwrap(response.user).isAdmin)
    }

    func testSendsTheRightRequest() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 200, body: "{}")

        try await client.send(IshiAPI.login(username: "Guest", password: "pw"))

        let request = try XCTUnwrap(StubURLProtocol.received.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/auth/login")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
    }

    /// A GET must not carry a Content-Type: some reverse proxies in front of self-hosted
    /// instances reject a GET that claims to have a body.
    func testGetsCarryNoContentType() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 200, body: #"{"books":[]}"#)

        _ = try await client.send(IshiAPI.books(), as: BooksResponse.self)
        let request = try XCTUnwrap(StubURLProtocol.received.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Content-Type"))
        // Checked through the stub's own capture, not `request.httpBody`: URLSession has already
        // turned any body into a stream by this point, so reading httpBody here would be nil
        // whether or not one was sent -- the assertion would pass vacuously.
        XCTAssertNil(StubURLProtocol.lastBody(method: "GET"))
    }

    /// The counterpart, so the check above cannot quietly stop meaning anything: a POST really
    /// does arrive with its body.
    func testPostsCarryTheirBody() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 200, body: "{}")

        try await client.send(IshiAPI.login(username: "Guest", password: "pw"))

        let body = try XCTUnwrap(StubURLProtocol.lastBody())
        let decoded = try IshiJSON.decode(LoginRequest.self, from: body)
        XCTAssertEqual(decoded.username, "Guest")
    }

    /// Several routes answer `{"ok":true}` that nobody reads, and a DELETE answers with nothing
    /// at all. Neither may be treated as a failure.
    func testBodilessResponsesSucceed() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 200, body: "")
        try await client.send(IshiAPI.deleteNote(manifestURL: "m", id: "i"))
    }

    // MARK: - Failures

    func testUnauthorizedIsDistinguishable() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 401, body: #"{"error":"Unauthorized"}"#)

        do {
            _ = try await client.send(IshiAPI.stats(), as: UserStats.self)
            XCTFail("expected a failure")
        } catch let error as APIError {
            XCTAssertTrue(error.isUnauthorized)
            XCTAssertFalse(error.isUnreachable)
            XCTAssertEqual(error.httpStatus, 401)
        }
    }

    /// The guest account this project's fixtures came from gets exactly this for every admin
    /// route, and the server's own wording is what should reach the user.
    func testForbiddenCarriesTheServersMessage() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 403, body: #"{"error":"Forbidden"}"#)

        do {
            _ = try await client.send(IshiAPI.loginThemeMode(), as: LoginThemeModeField.self)
            XCTFail("expected a failure")
        } catch let error as APIError {
            XCTAssertTrue(error.isForbidden)
            XCTAssertEqual(error.errorDescription, "Forbidden")
        }
    }

    /// A proxy or a misconfigured instance answers with HTML, not JSON. That must surface as the
    /// HTTP failure it is, with a sensible fallback message, rather than as a decode error about
    /// the error body.
    func testANonJSONErrorBodyStillProducesAnHTTPError() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(
            status: 502,
            body: "<html><body>Bad Gateway</body></html>",
            headers: ["Content-Type": "text/html"]
        )

        do {
            _ = try await client.send(IshiAPI.books(), as: BooksResponse.self)
            XCTFail("expected a failure")
        } catch let error as APIError {
            XCTAssertEqual(error.httpStatus, 502)
            XCTAssertEqual(error.errorDescription, "The server returned an error (502).")
        }
    }

    /// The distinction the login screen depends on: unreachable means fall through to the
    /// downloaded-only library, anything else means the session is genuinely gone.
    func testTransportFailuresAreUnreachableNotHTTP() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }

        do {
            _ = try await client.send(IshiAPI.me(), as: MeResponse.self)
            XCTFail("expected a failure")
        } catch let error as APIError {
            XCTAssertTrue(error.isUnreachable)
            XCTAssertFalse(error.isUnauthorized)
            XCTAssertNil(error.httpStatus)
        }
    }

    /// Kept separate from `.http` because a decode failure is a bug here or a server change --
    /// never anything the user can act on, and never a reason to sign them out.
    func testAWellFormedButUnexpectedBodyIsADecodeError() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 200, body: #"{"books":"not an array"}"#)

        do {
            _ = try await client.send(IshiAPI.books(), as: BooksResponse.self)
            XCTFail("expected a failure")
        } catch APIError.decoding {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    /// A 2xx with an empty body where one was expected still has to fail loudly rather than
    /// produce a default-constructed model, which would read as "this user has no books".
    func testAnEmptyBodyWhereAModelWasExpectedFails() async throws {
        try await client.configure(serverURL: "https://ishi.example.test")
        respond(status: 200, body: "")

        do {
            _ = try await client.send(IshiAPI.books(), as: BooksResponse.self)
            XCTFail("expected a failure")
        } catch APIError.decoding {
            // expected
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }
}
