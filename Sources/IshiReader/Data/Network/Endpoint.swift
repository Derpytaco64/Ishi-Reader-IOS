import Foundation

/// One request, described independently of how it is sent.
///
/// This replaces Retrofit's annotated `ApiService` interface. Retrofit generates the request from
/// `@GET("api/userdata/notes")` plus `@Query`/`@Body` annotations; with no equivalent in Swift,
/// the endpoint catalogue in `IshiAPI.swift` builds these values instead, and `APIClient` turns
/// one into a `URLRequest`. Keeping it an inert value rather than something that knows how to
/// send itself is what lets the URL-building rules be tested without a server.
public struct Endpoint: Hashable, Sendable {
    public enum Method: String, Sendable {
        case get = "GET"
        case post = "POST"
        case patch = "PATCH"
        case delete = "DELETE"
    }

    public let method: Method
    /// Server-relative, no leading slash -- e.g. "api/userdata/notes".
    public let path: String
    /// Sorted when the URL is built, so a given endpoint always produces the same URL and the
    /// tests can assert on it.
    public let query: [String: String]
    public let body: Data?

    public init(
        _ method: Method,
        _ path: String,
        query: [String: String] = [:],
        body: Data? = nil
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
    }

    /// Convenience for the common case of a JSON request body.
    public static func json<T: Encodable>(
        _ method: Method,
        _ path: String,
        query: [String: String] = [:],
        body: T
    ) throws -> Endpoint {
        Endpoint(method, path, query: query, body: try IshiJSON.encode(body))
    }
}

// MARK: - URL building

extension Endpoint {
    /// Characters left alone in a query value: the RFC 3986 unreserved set and nothing else.
    ///
    /// Deliberately stricter than `URLComponents.queryItems`, which leaves `+`, `=`, `:` and `/`
    /// untouched. Every userdata route is keyed by `manifestUrl`, and those URLs embed a
    /// base64-encoded filesystem path -- base64's alphabet includes `+` and `=`. Next.js reads
    /// the parameter through `URLSearchParams`, which decodes a bare `+` as a space, so a book
    /// whose path happened to encode with a `+` would hash to the wrong identity and silently
    /// lose its position, highlights and reading time. Encoding everything avoids having to know
    /// which characters are safe.
    static let queryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    /// Resolves against a configured base URL. Returns nil only if the result is not a valid URL,
    /// which at this point means the base URL was not what it claimed to be.
    public func url(relativeTo baseURL: URL) -> URL? {
        var string = baseURL.absoluteString
        if string.hasSuffix("/") { string.removeLast() }
        string += "/" + path

        if !query.isEmpty {
            let pairs = query.keys.sorted().map { key -> String in
                let name = key.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? key
                let value = query[key]?
                    .addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? ""
                return "\(name)=\(value)"
            }
            string += "?" + pairs.joined(separator: "&")
        }

        return URL(string: string)
    }
}

// MARK: - Server URL normalisation

public enum ServerURL {
    /// Turns whatever the user typed into a usable base URL.
    ///
    /// People type "reader.example.com" or a bare "192.168.1.23:15080" far more often than they
    /// type a scheme, so a missing one defaults to https rather than being rejected -- same
    /// behaviour as the Android client. A trailing slash is dropped so path joining stays
    /// predictable.
    ///
    /// - Throws: `APIError.invalidServerURL` when the result still is not an http(s) URL with a
    ///   host.
    public static func normalise(_ input: String) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw APIError.invalidServerURL(input) }

        // Keyed on "://" rather than a `hasPrefix("http")` check. Prefixing https onto something
        // that already carries a scheme produces nonsense that can still *parse* -- "ftp://x"
        // becomes "https://ftp://x", whose authority reads as host "ftp" -- so an input with any
        // scheme at all is either accepted as-is or rejected, never rewritten.
        let withScheme: String
        if let separator = trimmed.range(of: "://") {
            guard ["http", "https"].contains(trimmed[..<separator.lowerBound].lowercased()) else {
                throw APIError.invalidServerURL(input)
            }
            withScheme = trimmed
        } else {
            withScheme = "https://" + trimmed
        }

        guard var components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty
        else { throw APIError.invalidServerURL(input) }

        // Schemes are case-insensitive, so store one spelling rather than letting "HTTPS://" and
        // "https://" compare as two different servers in `configure`.
        components.scheme = scheme

        // Trailing slashes come off the *path*, after parsing, not off the raw input before it.
        // Stripping them first turns a scheme-only "https://" into "https:", which then has
        // another scheme prefixed onto it and validates as the host "https" -- a nonsense URL
        // accepted as a real one. CI caught exactly that.
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path

        guard let url = components.url else { throw APIError.invalidServerURL(input) }
        return url
    }
}
