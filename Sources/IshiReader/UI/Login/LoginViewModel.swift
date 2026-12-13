import Foundation
import Observation

/// Minimum length for a *new* password, matching the Android client. Note it does not apply to
/// signing in -- an account with no password yet signs in with the field blank.
private let minimumPasswordLength = 8

/// The login flow's four steps.
///
/// Mirrors the website's Jellyfin-style flow -- pick a profile, then that profile's password --
/// with one step the website does not need. The website is served *by* the instance, so it knows
/// where it is; a mobile client has to be told, which is what `.server` is for. It stays reachable
/// afterwards through "Change server", so moving between instances never means reinstalling.
public enum LoginStage: Sendable {
    case server
    case pick
    case password
    case setup
}

@MainActor
@Observable
public final class LoginViewModel {

    public private(set) var stage: LoginStage = .server

    public var serverURL: String = ""
    public private(set) var isConnecting = false
    public private(set) var connectError: String?

    /// The configured host, kept so the view can turn a server-relative `avatarUrl` into
    /// something loadable without an `await` in the middle of a view body.
    public private(set) var baseURL: URL?
    public private(set) var users: [PublicUser] = []
    public private(set) var selectedUser: PublicUser?

    public var password: String = ""
    public var confirmPassword: String = ""
    public private(set) var error: String?
    /// Epoch milliseconds a locked-out account can try again. Carried so the UI can say when
    /// rather than just "later".
    public private(set) var lockedUntil: Double?
    public private(set) var isSubmitting = false

    /// Instance-wide login appearance, read from the server before anyone signs in, so a
    /// self-hosted instance can theme its own login screen.
    public private(set) var accentColor: String?
    public private(set) var themeMode: ThemeMode = .dark

    public private(set) var isSignedIn = false
    /// True when sign-in was reached *without* a working connection -- the user is looking at a
    /// cached, downloaded-only library and needs telling.
    public private(set) var enteredOffline = false

    private let preferences: AppPreferences
    private let api: APIClient
    private let auth: AuthRepository

    public init(preferences: AppPreferences, api: APIClient, auth: AuthRepository) {
        self.preferences = preferences
        self.api = api
        self.auth = auth
        self.serverURL = preferences.serverURL ?? ""
    }

    /// Called when the screen appears. Auto-connects to a server already saved, so a returning
    /// user with a live session cookie never sees the login screen at all.
    public func start() async {
        guard !serverURL.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        await connect()
    }

    // MARK: - Connecting

    public func connect() async {
        let input = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            connectError = "Server URL is required"
            return
        }

        isConnecting = true
        connectError = nil
        defer { isConnecting = false }

        do {
            try await api.configure(serverURL: input)
        } catch {
            connectError = (error as? LocalizedError)?.errorDescription ?? "Invalid server URL"
            return
        }
        // Saved only once it parses, so a typo cannot become the value auto-connected to on every
        // future launch.
        preferences.serverURL = input
        baseURL = await api.baseURL

        switch await resolveExistingSession() {
        case .signedIn:
            preferences.wasLoggedIn = true
            isSignedIn = true
            return
        case .offline:
            // Unreachable, and this device has signed in here before. Let the user into their
            // downloaded books rather than hard-blocking on connectivity. A 401 from a server
            // that *did* answer never takes this path, so a genuinely expired session still
            // lands on the picker below.
            isSignedIn = true
            enteredOffline = true
            return
        case .needsLogin:
            break
        }

        await loadLoginAppearance()

        do {
            users = try await auth.listPublicUsers()
            stage = .pick
        } catch {
            connectError = (error as? LocalizedError)?.errorDescription
                ?? "Couldn't load accounts"
        }
    }

    private enum SessionResolution {
        case signedIn
        case offline
        case needsLogin
    }

    private func resolveExistingSession() async -> SessionResolution {
        do {
            let current = try await auth.fetchCurrentUser()
            // `isStale` means the cookie was never checked -- the server could not be reached and
            // this is the cached user. Android cannot tell these apart here, so it reports a
            // stale entry as a normal sign-in and never shows the offline notice.
            return current.isStale ? .offline : .signedIn
        } catch let apiError as APIError where apiError.isUnreachable {
            return preferences.wasLoggedIn ? .offline : .needsLogin
        } catch {
            return .needsLogin
        }
    }

    /// Best effort by design: an instance that has not set these, or cannot be reached, just
    /// means the app's own defaults. Never blocks reaching the account picker.
    private func loadLoginAppearance() async {
        accentColor = try? await auth.loginAccentColor()
        if let mode = try? await auth.loginThemeMode() {
            themeMode = mode
        }
    }

    /// Back to server entry, keeping the URL already typed so a small correction does not mean
    /// retyping the whole address.
    public func changeServer() {
        stage = .server
        users = []
        selectedUser = nil
        password = ""
        confirmPassword = ""
        error = nil
        lockedUntil = nil
        connectError = nil
    }

    // MARK: - Picking an account

    public func select(_ user: PublicUser) {
        selectedUser = user
        stage = .password
        password = ""
        confirmPassword = ""
        error = nil
        lockedUntil = nil
    }

    public func backToPicker() {
        selectedUser = nil
        stage = .pick
        password = ""
        confirmPassword = ""
        error = nil
        lockedUntil = nil
    }

    // MARK: - Submitting

    /// No blank-password guard, unlike a typical login form. An account that has never had a
    /// password signs in with the field left blank; typing something instead routes to
    /// `needsPasswordSetup` so the typed value becomes the first password. Rejecting an empty
    /// field here would make such accounts unreachable.
    public func submitLogin() async {
        guard let user = selectedUser, !isSubmitting else { return }

        isSubmitting = true
        error = nil
        lockedUntil = nil
        defer { isSubmitting = false }

        switch await auth.login(username: user.username, password: password) {
        case .loggedIn:
            preferences.wasLoggedIn = true
            isSignedIn = true
        case .needsPasswordSetup:
            stage = .setup
            password = ""
            confirmPassword = ""
        case .failed(let message, let deadline):
            error = message
            lockedUntil = deadline
        }
    }

    public func submitSetup() async {
        guard let user = selectedUser, !isSubmitting else { return }

        guard password.count >= minimumPasswordLength else {
            error = "Password must be at least \(minimumPasswordLength) characters"
            return
        }
        guard password == confirmPassword else {
            error = "Passwords don't match"
            return
        }

        isSubmitting = true
        error = nil
        defer { isSubmitting = false }

        switch await auth.setupPassword(userId: user.id, password: password) {
        case .loggedIn:
            preferences.wasLoggedIn = true
            isSignedIn = true
        case .needsPasswordSetup:
            // The server still says this account has no password, which means the write did not
            // take. Saying nothing would look like the button did nothing at all.
            error = "Couldn't set the password. Try again."
        case .failed(let message, _):
            error = message
        }
    }

    // MARK: - Derived display state

    /// The account's avatar as an absolute URL. `PublicUser.avatarUrl` is server-relative, so it
    /// needs the configured host prepended before anything can load it.
    public func avatarURL(for user: PublicUser) -> URL? {
        guard let path = user.avatarUrl, let baseURL else { return nil }
        let suffix = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return URL(string: baseURL.absoluteString + "/" + suffix)
    }

    /// "Locked until 14:32" rather than "try again later", when the server told us when.
    public var lockoutMessage: String? {
        guard let lockedUntil else { return nil }
        let date = Date(timeIntervalSince1970: lockedUntil / 1000)
        guard date > Date() else { return nil }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return "Try again after \(formatter.string(from: date))."
    }
}

#if DEBUG
public extension LoginViewModel {
    /// Builds a model parked in a given stage, for SwiftUI previews and the screenshot harness.
    ///
    /// Debug-only, and deliberately a factory on the real type rather than a separate fake: the
    /// screenshots are the only way to look at this UI without a Mac, so they have to render the
    /// same view with the same model that ships. A parallel preview type would let the two drift,
    /// and the drift would be invisible.
    static func preview(
        stage: LoginStage,
        users: [PublicUser] = [],
        selectedUser: PublicUser? = nil,
        error: String? = nil,
        lockedUntil: Double? = nil,
        connectError: String? = nil,
        accentColor: String? = nil,
        themeMode: ThemeMode = .dark,
        serverURL: String = "reader.example.com"
    ) -> LoginViewModel {
        let model = LoginViewModel(
            preferences: AppPreferences(defaults: UserDefaults(suiteName: "preview") ?? .standard),
            api: APIClient(),
            auth: AuthRepository(
                api: APIClient(),
                database: try! IshiDatabase.inMemory()
            )
        )
        model.stage = stage
        model.serverURL = serverURL
        model.users = users
        model.selectedUser = selectedUser
        model.error = error
        model.lockedUntil = lockedUntil
        model.connectError = connectError
        model.accentColor = accentColor
        model.themeMode = themeMode
        return model
    }

    /// Five accounts with no avatars, matching what a small self-hosted instance looks like.
    ///
    /// `nonisolated` because a *default argument* is evaluated in a nonisolated context, however
    /// `@MainActor` the function holding it is -- so a screenshot helper written as
    /// `user: PublicUser? = LoginViewModel.previewUsers.first` fails to compile without it. These
    /// fixtures are immutable value data with no reason to be actor-bound; the same applies to
    /// `previewBooks` and `previewShelves`.
    nonisolated static var previewUsers: [PublicUser] {
        ["Guest", "Test User 17", "Test User 6", "Test User 24", "Test User 10"]
            .enumerated()
            .map { index, name in
                PublicUser(id: "u\(index)", username: "user\(index)", name: name)
            }
    }
}
#endif
