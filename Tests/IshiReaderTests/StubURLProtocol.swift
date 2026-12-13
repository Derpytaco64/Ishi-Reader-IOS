import Foundation
import XCTest
@testable import IshiReader

/// Intercepts requests so `APIClient` -- and everything built on it -- can be exercised without a
/// server.
///
/// A `URLProtocol` stub rather than a protocol-oriented seam inside `APIClient`: the point is to
/// test the real `URLSession` path, including the `URLRequest` that actually gets built and the
/// status handling on the way back. A hand-rolled transport abstraction would test the
/// abstraction instead, and the repository tests would stop proving anything about the wire.
final class StubURLProtocol: URLProtocol {
    /// Answers a request with either a response plus body, or a failure.
    typealias Handler = (URLRequest) -> Result<(HTTPURLResponse, Data), Error>

    // Plain static mutable state: the project builds in Swift 5 language mode (see project.yml),
    // where this needs no isolation annotation, and each test resets it in setUp.
    static var handler: Handler?
    /// Every request that reached the transport, so assertions can check what was sent.
    static var received: [URLRequest] = []
    /// Each request's body, resolved at the point of interception -- parallel to `received`.
    ///
    /// Separate because `URLRequest.httpBody` is **nil by the time a custom `URLProtocol` sees
    /// it**: `URLSession` converts the body into an `httpBodyStream` first. Reading `httpBody`
    /// here silently yields nil for every POST, which means an `XCTAssertNil(request.httpBody)`
    /// passes whether or not a body was sent, and an `XCTUnwrap` of it always fails. Both
    /// happened.
    static var receivedBodies: [Data?] = []

    static func reset() {
        handler = nil
        received = []
        receivedBodies = []
    }

    /// The body of the most recent request made with `method`.
    static func lastBody(method: String = "POST") -> Data? {
        for index in received.indices.reversed() where received[index].httpMethod == method {
            return receivedBodies[index]
        }
        return nil
    }

    /// Drains `httpBodyStream`, falling back to `httpBody` for a request built by hand rather
    /// than sent through a session. Internal rather than private because a stub that *responds*
    /// to what was sent -- see `StubPrefsServer` -- needs it too.
    static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }

        stream.open()
        defer { stream.close() }

        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data.isEmpty ? nil : data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.received.append(request)
        Self.receivedBodies.append(Self.body(of: request))
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        switch handler(request) {
        case .success(let (response, data)):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Shared test fixtures for the stubbed stack

extension StubURLProtocol {
    /// Routes by path so a test can stub several endpoints at once -- a repository call often
    /// makes two (login then me), and stubbing one response for both would prove nothing.
    ///
    /// `routes` maps a path like "/api/auth/me" to its reply. An unrouted path answers 404, which
    /// shows up as a clear HTTP failure rather than a hang.
    static func route(_ routes: [String: Result<(status: Int, body: String), Error>]) {
        handler = { request in
            let path = request.url?.path ?? ""
            guard let route = routes[path] else {
                return .success((
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: 404,
                        httpVersion: "HTTP/1.1",
                        headerFields: nil
                    )!,
                    Data(#"{"error":"no stub for this path"}"#.utf8)
                ))
            }
            switch route {
            case .success(let (status, body)):
                return .success((
                    HTTPURLResponse(
                        url: request.url!,
                        statusCode: status,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!,
                    Data(body.utf8)
                ))
            case .failure(let error):
                return .failure(error)
            }
        }
    }

    static func ok(_ body: String) -> Result<(status: Int, body: String), Error> {
        .success((status: 200, body: body))
    }

    static func status(
        _ code: Int,
        _ body: String = "{}"
    ) -> Result<(status: Int, body: String), Error> {
        .success((status: code, body: body))
    }

    static func unreachable() -> Result<(status: Int, body: String), Error> {
        .failure(URLError(.cannotConnectToHost))
    }
}

/// Builds an `APIClient` wired to `StubURLProtocol`, configured against a fixed server.
func makeStubbedAPIClient(
    cookieStorage: HTTPCookieStorage = .shared
) async throws -> APIClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    let client = APIClient(cookieStorage: cookieStorage, configuration: configuration)
    try await client.configure(serverURL: "https://ishi.example.test")
    return client
}
