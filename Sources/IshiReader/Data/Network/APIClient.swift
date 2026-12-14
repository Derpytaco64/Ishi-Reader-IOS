import Foundation

/// Talks to one Ishi-Read instance.
///
/// The server address is something the user types -- it is a self-hosted app, there is no fixed
/// API host -- so the base URL is settable at runtime rather than baked in, mirroring
/// `NetworkModule.configure` on Android. Unlike Retrofit there is nothing to rebuild when it
/// changes: the URL is resolved per request.
///
/// An `actor` because `baseURL` is mutated from the settings screen while requests are in flight
/// from several screens at once.
public actor APIClient {

    public private(set) var baseURL: URL?

    private let session: URLSession

    /// Authentication is an httpOnly `ishi_session` cookie, not a bearer token, so every request
    /// has to carry the cookie jar.
    ///
    /// `HTTPCookieStorage.shared` is all that takes: the server sets a 30-day `Max-Age`, and
    /// Foundation persists any cookie with an expiry to the app container and reloads it on
    /// launch. Android needed a hand-written `PersistentCookieJar` only because OkHttp ships no
    /// cookie store at all.
    ///
    /// This is also why there is no Keychain code here, which the plan had pencilled in: the only
    /// secret is that cookie, and moving it to the Keychain would mean reimplementing cookie
    /// persistence by hand for no real gain -- the container already gets
    /// `CompleteUntilFirstUserAuthentication` protection, the same as anywhere else the app
    /// writes.
    private let cookieStorage: HTTPCookieStorage

    public init(
        cookieStorage: HTTPCookieStorage = .shared,
        configuration: URLSessionConfiguration = APIClient.defaultConfiguration()
    ) {
        self.cookieStorage = cookieStorage
        configuration.httpCookieStorage = cookieStorage
        self.session = URLSession(configuration: configuration)
    }

    public static func defaultConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        // Matches the Android client's 30s read timeout. Deliberately not relying on
        // `waitsForConnectivity`: an offline cold start has to fail quickly so the login screen
        // can fall through to the downloaded-only library instead of hanging on a spinner.
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        return configuration
    }

    // MARK: - Configuration

    /// - Throws: `APIError.invalidServerURL` if the input cannot be made into an http(s) URL.
    public func configure(serverURL: String) throws {
        let url = try ServerURL.normalise(serverURL)
        guard url != baseURL else { return }
        baseURL = url
        Log.network.info("configured server (host length \(url.host?.count ?? 0))")
    }

    public var isConfigured: Bool { baseURL != nil }

    /// Scheme, host and port of the configured server with no trailing slash -- lets callers turn
    /// a server-relative path (a `PublicUser.avatarUrl`, a `Book.cover`) into something loadable.
    public func absoluteURL(forServerPath path: String) -> URL? {
        guard let baseURL else { return nil }
        let suffix = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return URL(string: baseURL.absoluteString + "/" + suffix)
    }

    /// Drops the session cookie. Called after a logout, and after a 401 that proves the stored
    /// cookie is dead, so the next launch goes straight to the login screen.
    public func clearSession() {
        guard let baseURL, let cookies = cookieStorage.cookies(for: baseURL) else { return }
        for cookie in cookies { cookieStorage.deleteCookie(cookie) }
        Log.session.info("cleared \(cookies.count) cookie(s) for the configured server")
    }

    // MARK: - Sending

    /// Sends a request and decodes its body.
    public func send<T: Decodable>(_ endpoint: Endpoint, as type: T.Type) async throws -> T {
        let data = try await perform(endpoint)
        do {
            return try IshiJSON.decode(type, from: data)
        } catch {
            // Public on purpose: a DecodingError names the type and the coding key it choked on,
            // not the value, and without it a decode failure on a device is undiagnosable.
            Log.network.error(
                "decode failed for \(endpoint.path, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            throw APIError.decoding(underlying: error)
        }
    }

    /// Sends a request whose response body is not needed. Several routes answer `{"ok": true}`,
    /// which no caller reads.
    public func send(_ endpoint: Endpoint) async throws {
        _ = try await perform(endpoint)
    }

    /// Streams a response to a file rather than into memory -- the publication download, which
    /// runs to hundreds of megabytes for an audiobook. The Android client marks the same call
    /// `@Streaming` for the same reason.
    ///
    /// The returned file lives in a temporary location and must be moved before this function is
    /// called again.
    ///
    /// `onProgress` is optional, and a caller that passes nothing gets exactly the call this had
    /// in Phase 3 -- no delegate is created at all.
    /// Reports bytes as they arrive. Called on a `URLSession` delegate queue, not here.
    public typealias ProgressHandler = @Sendable (_ received: Int64, _ expected: Int64?) -> Void

    public func download(
        _ endpoint: Endpoint,
        onProgress: ProgressHandler? = nil
    ) async throws -> DownloadedFile {
        let request = try urlRequest(for: endpoint)
        // A *per-task* delegate, which is what makes byte progress possible without giving the
        // whole session one: a session-wide delegate replaces the async convenience entirely and
        // every other call here would have to be rewritten around callbacks. Phase 3 deferred
        // progress for exactly that reason (finding 46); `download(for:delegate:)` is the seam
        // that made it a small change rather than a rewrite of the client.
        let delegate = onProgress.map(DownloadProgressDelegate.init)
        do {
            let (fileURL, response) = try await session.download(for: request, delegate: delegate)
            do {
                try check(response, body: nil, endpoint: endpoint)
            } catch {
                // A refusal has a body too, and it was written to disk like any other. Nothing
                // will ever read it, and the caller gets an error rather than a path to clean up.
                try? FileManager.default.removeItem(at: fileURL)
                throw error
            }
            return DownloadedFile(url: fileURL, response: response)
        } catch let error as URLError {
            throw APIError.unreachable(error)
        }
    }

    private func perform(_ endpoint: Endpoint) async throws -> Data {
        let request = try urlRequest(for: endpoint)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            Log.network.info(
                "\(endpoint.method.rawValue, privacy: .public) \(endpoint.path, privacy: .public) unreachable: \(error.code.rawValue)"
            )
            throw APIError.unreachable(error)
        }
        try check(response, body: data, endpoint: endpoint)
        return data
    }

    private func check(_ response: URLResponse, body: Data?, endpoint: Endpoint) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard !(200..<300).contains(http.statusCode) else { return }

        // Every route that rejects a request answers with `{"error": "..."}`, and the wording is
        // written to be shown ("Username is required", "Forbidden"). Fall back to nil rather than
        // surfacing a parse failure for a body that was never JSON.
        var message: String?
        if let body, let parsed = try? IshiJSON.decode(APIErrorBody.self, from: body) {
            message = parsed.error
        }
        Log.network.info(
            "\(endpoint.method.rawValue, privacy: .public) \(endpoint.path, privacy: .public) -> \(http.statusCode)"
        )
        throw APIError.http(status: http.statusCode, message: message, body: body)
    }

    private func urlRequest(for endpoint: Endpoint) throws -> URLRequest {
        guard let baseURL else { throw APIError.notConfigured }
        guard let url = endpoint.url(relativeTo: baseURL) else {
            throw APIError.invalidServerURL(baseURL.absoluteString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = endpoint.body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }
}

// MARK: - Download progress

/// Turns `URLSession`'s delegate callback into the one number a progress ring needs.
///
/// A per-task delegate, handed to a single `download(for:delegate:)` call and released with it,
/// so the session itself stays delegate-free and every other request keeps using the plain async
/// API.
private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate {

    private let onProgress: APIClient.ProgressHandler

    init(onProgress: @escaping APIClient.ProgressHandler) {
        self.onProgress = onProgress
    }

    /// Required by the protocol and deliberately empty: with `download(for:delegate:)` the
    /// session hands the finished file back through the `await`, and anything moved out from
    /// under it here would be moving a file the caller is about to be given.
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {}

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        // `NSURLSessionTransferSizeUnknown` (-1) whenever the server sent no `Content-Length`,
        // which a chunked response does not. A ring with no total draws as indeterminate rather
        // than as a bar that is somehow -1 long.
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        onProgress(totalBytesWritten, expected)
    }
}
