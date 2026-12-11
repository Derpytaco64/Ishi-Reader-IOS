import Foundation

/// The handful of settings the app cannot derive and the server does not own.
///
/// Ports `AppPreferences.kt` (DataStore) onto `UserDefaults`. Everything *else* the user can
/// configure -- theme, accent colour, cover size, shelf order -- deliberately lives in the
/// server's library-prefs blob instead, so it follows them across devices. What is here is only
/// what is genuinely per-device.
///
/// Not `@Observable`. These are read at a few decision points rather than driving a view, and the
/// screens that do show them (the login form, the downloaded-only filter) already hold their own
/// observable state. Making this observable too would mean two sources of truth for the same
/// text field.
public final class AppPreferences {

    private enum Keys {
        static let serverURL = "server_url"
        static let wasLoggedIn = "was_logged_in"
        static let showDownloadedOnly = "show_downloaded_only"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The Ishi-Read instance to talk to. Nil until the user has entered one.
    public var serverURL: String? {
        get { defaults.string(forKey: Keys.serverURL) }
        // Normalising is `ServerURL.normalise`'s job and happens before this is written; the
        // trailing-slash trim is kept anyway so a value stored by an older build stays tidy.
        set {
            guard var value = newValue else {
                defaults.removeObject(forKey: Keys.serverURL)
                return
            }
            while value.hasSuffix("/") { value.removeLast() }
            defaults.set(value, forKey: Keys.serverURL)
        }
    }

    /// Whether the last connection attempt actually signed in.
    ///
    /// A coarser signal than the session cookie, and used for exactly one decision: whether a
    /// cold start that *cannot reach the server* should let the user into their downloaded
    /// library anyway, rather than blocking on connectivity. The cookie is the real session;
    /// this is "we have been signed in here before, so an unreachable server is a network
    /// problem and not a logged-out one".
    public var wasLoggedIn: Bool {
        get { defaults.bool(forKey: Keys.wasLoggedIn) }
        set { defaults.set(newValue, forKey: Keys.wasLoggedIn) }
    }

    /// The library's "only show downloaded books" toggle. Deliberately *not* part of the
    /// server-synced settings: which books are downloaded differs per device, so a shared value
    /// would hide books that are present on one phone and absent on another.
    public var showDownloadedOnly: Bool {
        get { defaults.bool(forKey: Keys.showDownloadedOnly) }
        set { defaults.set(newValue, forKey: Keys.showDownloadedOnly) }
    }

    /// Everything this store owns, for a sign-out that should not leave the next user looking at
    /// the previous one's server.
    public func clear() {
        for key in [Keys.serverURL, Keys.wasLoggedIn, Keys.showDownloadedOnly] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Keeps the server URL but forgets the session. What a deliberate sign-out does: the user
    /// almost certainly wants to sign back into the same instance.
    public func clearSession() {
        defaults.removeObject(forKey: Keys.wasLoggedIn)
    }
}

// Not ported: `last_dismissed_update_version`. It belongs to the Android build's own APK
// self-update prompt, which has no iOS counterpart -- SideStore handles refreshing a sideloaded
// app. Revisit in Phase 9 if the update check turns out to be worth having in some form.
