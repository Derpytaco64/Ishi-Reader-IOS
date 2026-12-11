import Foundation

/// What a failed call to an Ishi-Read instance can be.
///
/// The Android client funnels everything into `ApiResult.Failure(message, isNetworkError,
/// isAuthError)`. Swift gets a real error type instead and keeps those two flags as computed
/// properties, because the distinction they draw matters in exactly two places and is easy to
/// lose:
///
/// * `isUnreachable` separates "could not reach the server at all" from "the server answered and
///   said no". The login screen needs it to tell an offline launch apart from an actually
///   expired session, so a user with no connectivity still gets into their downloaded library
///   instead of being bounced to a login form.
/// * `isUnauthorized` on an AniList route means the *third-party* account needs reconnecting, not
///   that this app's own session expired -- the two produce very different advice.
public enum APIError: Error {
    /// No server URL configured yet. A programmer error, not a user-facing one.
    case notConfigured
    /// The string the user typed is not a usable base URL.
    case invalidServerURL(String)
    /// Transport failure: no route to host, TLS rejection, timeout, aeroplane mode.
    case unreachable(URLError)
    /// The server answered with a non-2xx status. `message` is its own `{"error": "..."}` body
    /// where it sent one, and `body` is that response verbatim.
    ///
    /// The raw body is kept because some routes put structured data in a failure. A 401 from
    /// /api/auth/login carries `lockedUntil`, the moment a locked-out account can try again,
    /// which is the difference between telling someone "try again later" and telling them when.
    /// Use `decodeBody(_:)` to read it.
    case http(status: Int, message: String?, body: Data?)
    /// A 2xx body that did not match the model. Always a bug here or a server change, never
    /// something the user can act on -- which is why it is kept distinct from `.http`.
    case decoding(underlying: Error)

    /// True only when the request never reached a server.
    public var isUnreachable: Bool {
        if case .unreachable = self { return true }
        return false
    }

    public var isUnauthorized: Bool {
        if case .http(let status, _, _) = self { return status == 401 }
        return false
    }

    public var isForbidden: Bool {
        if case .http(let status, _, _) = self { return status == 403 }
        return false
    }

    public var httpStatus: Int? {
        if case .http(let status, _, _) = self { return status }
        return nil
    }

    /// Reads a route-specific failure body, for the handful of routes that put more than a message
    /// in one. Nil for any error that is not an HTTP failure, or whose body does not match.
    public func decodeBody<T: Decodable>(_ type: T.Type) -> T? {
        guard case .http(_, _, let body) = self, let body else { return nil }
        return try? IshiJSON.decode(type, from: body)
    }
}

extension APIError: LocalizedError {
    /// Shown to the user, so it leans on the server's own wording where there is any -- Ishi-Read
    /// writes messages meant to be read ("Username is required", "Invalid credentials").
    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "No server configured yet."
        case .invalidServerURL(let input):
            return "\"\(input)\" isn't a valid server address."
        case .unreachable:
            return "Couldn't reach the server."
        case .http(let status, let message, _):
            if let message, !message.isEmpty { return message }
            switch status {
            case 401: return "Your session has expired. Sign in again."
            case 403: return "You don't have permission to do that."
            case 404: return "That isn't available on this server."
            default: return "The server returned an error (\(status))."
            }
        case .decoding:
            return "The server sent something this app didn't understand."
        }
    }
}
