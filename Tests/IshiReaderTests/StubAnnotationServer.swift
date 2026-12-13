import Foundation
@testable import IshiReader

/// A stand-in for the three `/api/userdata/{highlights,bookmarks,notes}` routes that actually
/// remembers what was upserted.
///
/// The same argument `StubPrefsServer` makes, and it applies here even more sharply. The store is
/// local-first with an outbox: a save writes the cache, queues the write, pushes it, and clears
/// the queue on success. Against a stub that always answers with an empty list, the next read
/// then adopts that empty list, overwrites the cache, and the highlight made a moment ago is gone
/// -- so a correct implementation fails, and the obvious "fix" would be to stop clearing the
/// outbox or to stop trusting the server, both of which would be real bugs.
///
/// Ishi-Read stores whatever item JSON it is given under the item's own id and serves the list
/// back. That is all this does.
final class StubAnnotationServer {

    /// Insertion-ordered, because a list that comes back in a different order every run makes a
    /// failing assertion impossible to read. The real server's `listStore.ts` appends too.
    private var lists: [String: [(id: String, item: JSONValue)]] = [:]

    /// Every upsert body received, in order, so a test can assert on what was actually sent.
    private(set) var receivedUpserts: [JSONValue] = []

    static let highlights = "/api/userdata/highlights"
    static let bookmarks = "/api/userdata/bookmarks"
    static let notes = "/api/userdata/notes"

    init() {}

    /// Puts an item in the "server" without going through the client -- for the cases that need
    /// an annotation this client did not write, such as one whose locator it cannot parse.
    func seed(_ path: String, _ item: JSONValue) {
        guard let id = item["id"]?.stringValue else { return }
        lists[path, default: []].append((id, item))
    }

    func items(_ path: String) -> [JSONValue] {
        (lists[path] ?? []).map(\.item)
    }

    func install() {
        StubURLProtocol.handler = { [weak self] request in
            guard let self else {
                return .success((Self.response(request, 503), Data(#"{"error":"gone"}"#.utf8)))
            }
            return self.answer(request)
        }
    }

    /// Everything fails, while what has already been stored stays stored -- which is what a
    /// server going away actually looks like.
    func goOffline() {
        StubURLProtocol.handler = { _ in .failure(URLError(.cannotConnectToHost)) }
    }

    private func answer(_ request: URLRequest) -> Result<(HTTPURLResponse, Data), Error> {
        let path = request.url?.path ?? ""
        guard [Self.highlights, Self.bookmarks, Self.notes].contains(path) else {
            return .success((Self.response(request, 404), Data(#"{"error":"no stub for this path"}"#.utf8)))
        }

        switch request.httpMethod {
        case "POST":
            if let data = StubURLProtocol.body(of: request),
               let body = try? IshiJSON.decode(JSONValue.self, from: data),
               let item = body["item"],
               let id = item["id"]?.stringValue
            {
                receivedUpserts.append(body)
                var list = lists[path] ?? []
                if let index = list.firstIndex(where: { $0.id == id }) {
                    list[index] = (id, item)
                } else {
                    list.append((id, item))
                }
                lists[path] = list
            }
            return .success((Self.response(request, 200), Data(#"{"ok":true}"#.utf8)))

        case "DELETE":
            if let id = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value
            {
                lists[path]?.removeAll { $0.id == id }
            }
            return .success((Self.response(request, 200), Data(#"{"ok":true}"#.utf8)))

        default:
            let body = (try? IshiJSON.encode(JSONValue.object(["items": .array(items(path))])))
                ?? Data(#"{"items":[]}"#.utf8)
            return .success((Self.response(request, 200), body))
        }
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
