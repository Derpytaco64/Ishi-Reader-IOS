import Foundation
import GRDB

/// Richer than a plain success/failure because the website's own login flow branches three ways
/// on one /api/auth/login response, and the iOS client has to match it or accounts with no
/// password set become unreachable.
public enum LoginOutcome: Sendable {
    case loggedIn(PublicUser)
    /// This account has no password yet and the user typed one, so the typed value becomes their
    /// first password. Note the server answers this with **200**, not an error status -- it is a
    /// branch, not a failure.
    case needsPasswordSetup(userId: String)
    /// Wrong password, a disabled account, or a lockout. `lockedUntil` is epoch milliseconds and
    /// present only for the lockout case.
    case failed(message: String, lockedUntil: Double?)
}

public enum AuthError: Error, LocalizedError {
    /// The server was reachable and said no. Distinct from `APIError.unreachable`: one means sign
    /// in again, the other means check the network.
    case notSignedIn
    /// A 2xx that did not contain what the route is documented to return.
    case unexpectedResponse

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: return "You're not signed in."
        case .unexpectedResponse: return "The server's reply was missing something."
        }
    }
}

/// A user, plus whether it is actually current.
///
/// Android's `fetchCurrentUser` returns a cached user as a plain success, which loses the fact
/// that the server was never reached. The distinction is worth keeping: the top bar should be
/// able to say it is showing a stale name rather than quietly implying a live session.
public struct CurrentUser: Hashable, Sendable {
    public let user: PublicUser
    /// True when this came from the on-device cache because the server could not be reached.
    public let isStale: Bool
}

/// Signing in, the account picker, and the signed-in user's own profile.
///
/// A plain class, not an actor or `@Observable`: it holds only immutable references and keeps no
/// state of its own. The observable state belongs to the view models, so there is one source of
/// truth for what a screen is showing.
public final class AuthRepository {

    private let api: APIClient
    private let database: IshiDatabase

    public init(api: APIClient, database: IshiDatabase) {
        self.api = api
        self.database = database
    }

    // MARK: - Signing in

    /// The unauthenticated account picker list. Disabled accounts and admin-only fields are
    /// already stripped server-side.
    public func listPublicUsers() async throws -> [PublicUser] {
        try await api.send(IshiAPI.publicUsers(), as: PublicUsersResponse.self).users
    }

    /// An empty `password` is meaningful, not a validation error to catch here: an account that
    /// has never had a password signs in by leaving the field blank, and typing something instead
    /// routes to `needsPasswordSetup` so the typed value becomes the first password. The login
    /// form must therefore allow submitting an empty password.
    public func login(username: String, password: String) async -> LoginOutcome {
        do {
            let response = try await api.send(
                try IshiAPI.login(username: username, password: password),
                as: LoginResponse.self
            )
            // Checked before `ok`, because this arrives as a 200 with no `ok` field at all.
            if response.needsPasswordSetup == true, let userId = response.userId {
                return .needsPasswordSetup(userId: userId)
            }
            guard response.ok == true else {
                return .failed(message: response.error ?? "Login failed", lockedUntil: nil)
            }
            return try await signedIn()
        } catch let error as APIError {
            return .failed(message: message(for: error), lockedUntil: lockedUntil(from: error))
        } catch {
            return .failed(message: error.localizedDescription, lockedUntil: nil)
        }
    }

    /// Only reachable for an account with no password yet.
    public func setupPassword(userId: String, password: String) async -> LoginOutcome {
        do {
            let response = try await api.send(
                try IshiAPI.setupPassword(userId: userId, password: password),
                as: LoginResponse.self
            )
            guard response.ok == true else {
                return .failed(
                    message: response.error ?? "Couldn't set password",
                    lockedUntil: nil
                )
            }
            return try await signedIn()
        } catch let error as APIError {
            return .failed(message: message(for: error), lockedUntil: lockedUntil(from: error))
        } catch {
            return .failed(message: error.localizedDescription, lockedUntil: nil)
        }
    }

    /// The session cookie is set by the login response; this is the read-back that turns it into
    /// a user. A failure here after a successful login means the cookie did not stick, which is
    /// worth reporting as a login failure rather than silently landing on an empty library.
    private func signedIn() async throws -> LoginOutcome {
        do {
            return .loggedIn(try await fetchCurrentUser().user)
        } catch {
            return .failed(
                message: (error as? LocalizedError)?.errorDescription
                    ?? "Signed in, but couldn't load your account",
                lockedUntil: nil
            )
        }
    }

    public func logout() async {
        // Best effort: the local session is cleared either way, so a server that cannot be
        // reached does not trap the user in a signed-in state.
        try? await api.send(IshiAPI.logout())
        await api.clearSession()
        // Android leaves the cached user behind here. Clearing it is the better behaviour: after
        // a deliberate sign-out an offline cold start should show nobody, not the name of
        // whoever used the app last.
        try? await database.writer.write { database in
            _ = try CachedUserRecord.deleteAll(database)
        }
    }

    // MARK: - The signed-in user

    /// Who is signed in.
    ///
    /// The three outcomes are deliberately different, and this distinction is what makes offline
    /// entry work:
    ///
    /// * The server answers with a user -- cached and returned.
    /// * The server answers and says no -- `AuthError.notSignedIn`. A real logged-out state.
    /// * The server cannot be reached -- the cached user, marked stale. Only when nothing has
    ///   ever been cached (a first launch with no connectivity) does this surface as a failure.
    public func fetchCurrentUser() async throws -> CurrentUser {
        do {
            let response = try await api.send(IshiAPI.me(), as: MeResponse.self)
            guard let user = response.user else { throw AuthError.notSignedIn }
            // Ignored on purpose: a cache write failing must not fail a live sign-in.
            try? await cache(user)
            return CurrentUser(user: user, isStale: false)
        } catch let error as APIError where error.isUnreachable {
            if let cached = try await cachedUser() {
                Log.session.info("server unreachable; using the cached user")
                return CurrentUser(user: cached, isStale: true)
            }
            throw error
        } catch is APIError {
            // The server responded. Whatever it said, it was not "here is your user".
            throw AuthError.notSignedIn
        }
    }

    /// The last known user with no network call at all, for painting the top bar on launch before
    /// the server check completes.
    public func cachedUser() async throws -> PublicUser? {
        try await database.writer.read { database in
            try CachedUserRecord.fetchOne(database, key: singletonRowID)?.user
        }
    }

    // MARK: - Profile

    /// `dataURL` is a "data:image/png;base64,..." string, the same shape the website's own
    /// uploader produces. Returns the new cache-busted, server-relative avatar path.
    public func uploadAvatar(dataURL: String) async throws -> String {
        let response = try await api.send(
            try IshiAPI.uploadAvatar(dataURL: dataURL),
            as: AvatarUploadResponse.self
        )
        guard let avatarUrl = response.avatarUrl else { throw AuthError.unexpectedResponse }
        return avatarUrl
    }

    /// Self-service display-name change only -- username changes stay admin-only.
    public func updateProfile(name: String) async throws -> PublicUser {
        let response = try await api.send(
            try IshiAPI.updateProfile(name: name),
            as: UpdateProfileResponse.self
        )
        guard let user = response.user else { throw AuthError.unexpectedResponse }
        try? await cache(user)
        return user
    }

    public func changePassword(current: String, new: String) async throws {
        let response = try await api.send(
            try IshiAPI.changePassword(current: current, new: new),
            as: ChangePasswordResponse.self
        )
        guard response.ok else { throw AuthError.unexpectedResponse }
    }

    // Avatar, profile and password are the three routes whose validation messages matter -- image
    // too large, password too short, current password wrong. Android has a `serverErrorMessage`
    // helper to dig those out of the error body; here `APIError.errorDescription` already prefers
    // the server's own `{"error": "..."}` wording, so rethrowing is enough.

    // MARK: - Login screen appearance

    /// Instance-wide login appearance, readable without a session. Both are best-effort: a server
    /// that has not set them, or cannot be reached, just means the app's own defaults.
    public func loginAccentColor() async throws -> String {
        try await api.send(IshiAPI.loginAccentColor(), as: LoginAccentColorField.self)
            .loginAccentColor
    }

    public func loginThemeMode() async throws -> ThemeMode {
        let field = try await api.send(IshiAPI.loginThemeMode(), as: LoginThemeModeField.self)
        return ThemeMode.fromKey(field.loginThemeMode)
    }

    // MARK: - Private

    private func cache(_ user: PublicUser) async throws {
        try await database.writer.write { database in
            try CachedUserRecord(user: user).save(database)
        }
    }

    private func message(for error: APIError) -> String {
        error.errorDescription ?? "Login failed"
    }

    /// The lockout deadline, which the login route puts in the body of its 401 alongside the
    /// message. Lets the UI say when rather than just "later".
    private func lockedUntil(from error: APIError) -> Double? {
        error.decodeBody(LoginResponse.self)?.lockedUntil
    }
}
