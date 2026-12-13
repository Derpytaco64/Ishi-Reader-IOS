import Foundation
@testable import IshiReader

/// A stand-in for `/api/userdata/library-prefs` that actually remembers what was patched.
///
/// Worth the extra moving part, because a *static* stub of this endpoint does not merely simplify
/// the server -- it misrepresents it, and in a direction that makes working code look broken.
/// `LibraryPrefsRepository` is local-first with an outbox: a patch writes the cache and the
/// outbox, pushes, and clears the outbox on success. Against a stub that keeps answering with the
/// blob it started with, the next read then re-fetches that original blob, overwrites the cache
/// with it, and the value the test just wrote is gone -- so a passing implementation fails, and
/// the obvious "fix" would be to stop clearing the outbox, which would be a real bug.
///
/// Ishi-Read shallow-merges each POST into the stored object and serves the result. That is all
/// this does. Nulls are stored rather than removed, matching the server's own `{...old, ...new}`
/// and the way a cleared accent colour is sent as an explicit null.
final class StubPrefsServer {

    /// The blob as the "server" currently holds it. Readable so a test can assert on what was
    /// actually sent rather than only on what can be read back through the repository.
    private(set) var blob: [String: JSONValue]

    /// Every patch body received, in order -- for asserting that a patch carried *only* the keys
    /// it meant to, which is what keeps this client from clobbering keys the website owns.
    private(set) var receivedPatches: [[String: JSONValue]] = []

    init(_ blob: [String: JSONValue] = [:]) {
        self.blob = blob
    }

    /// Installs this as `StubURLProtocol`'s handler. `extraRoutes` are answered as usual, so a
    /// test can stub the library listing alongside.
    func install(_ extraRoutes: [String: Result<(status: Int, body: String), Error>] = [:]) {
        StubURLProtocol.handler = { [weak self] request in
            let path = request.url?.path ?? ""

            if path == "/api/userdata/library-prefs", let self {
                return self.answer(request)
            }
            if let route = extraRoutes[path] {
                switch route {
                case .success(let (status, body)):
                    return .success((Self.response(request, status), Data(body.utf8)))
                case .failure(let error):
                    return .failure(error)
                }
            }
            return .success((
                Self.response(request, 404),
                Data(#"{"error":"no stub for this path"}"#.utf8)
            ))
        }
    }

    /// Makes every request to this endpoint fail, for the offline cases, while keeping whatever
    /// has already been stored -- which is what a server going away actually looks like.
    func goOffline(_ extraRoutes: [String: Result<(status: Int, body: String), Error>] = [:]) {
        var routes = extraRoutes
        routes["/api/userdata/library-prefs"] = StubURLProtocol.unreachable()
        StubURLProtocol.route(routes)
    }

    private func answer(_ request: URLRequest) -> Result<(HTTPURLResponse, Data), Error> {
        if request.httpMethod == "POST" {
            if let data = StubURLProtocol.body(of: request),
               let patch = try? IshiJSON.decode([String: JSONValue].self, from: data) {
                receivedPatches.append(patch)
                blob.merge(patch) { _, new in new }
            }
            return .success((Self.response(request, 200), Data(#"{"ok":true}"#.utf8)))
        }

        let body = (try? IshiJSON.encode(LibraryPrefsResponse(libraryPrefs: .object(blob))))
            ?? Data(#"{"libraryPrefs":{}}"#.utf8)
        return .success((Self.response(request, 200), body))
    }

    private static func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
    }
}
