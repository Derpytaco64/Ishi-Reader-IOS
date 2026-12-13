import Foundation

/// On-device store for in-book reading preferences.
///
/// Ports `ReaderPreferencesStore.kt` (DataStore) onto `UserDefaults`, keeping its shape: one JSON
/// blob per book kind, under its own key.
///
/// **Local-only, deliberately, and not an oversight to fix later.** The website syncs exactly two
/// of these -- theme and font family -- through `/api/userdata/settings`, and keeps size, spacing
/// and layout per-device on the reasoning that a phone and a desktop are legitimately read
/// differently. The Android build does not wire up even that narrow sync. Matching Android here
/// means an iPhone and an iPad disagree about font size, which is the intended behaviour; it also
/// means nothing in this file can leak a reading preference to the server before Phase 5's sync
/// work decides what should.
///
/// **Two blobs, not one.** The comic key exists and is never written to yet. It is here because
/// the Android build learned the hard way that sharing one object was wrong: picking Dark or
/// right-to-left while reading a manga silently changed the next EPUB too. Phase 7 fills it in;
/// having the key already means the EPUB blob's shape does not have to change then.
///
/// Not `@Observable`, same reasoning as ``AppPreferences``: ``ReaderViewModel`` holds the live
/// settings and drives the sheet. A second observable source for the same values would mean two
/// of them disagreeing mid-edit.
public final class ReaderPreferencesStore {

    private enum Keys {
        static let epub = "reader_settings_json"
        static let comic = "reader_settings_json_comic"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The stored settings, or freshly defaulted ones.
    ///
    /// A blob that cannot be decoded is treated as absent rather than thrown: the reader opens
    /// with defaults and the next save overwrites it. Refusing to open a book because a settings
    /// blob is malformed would be the wrong trade in a sideloaded app with no way to clear it.
    public func settings(isComic: Bool = false) -> ReaderSettings {
        guard let data = defaults.data(forKey: key(isComic)) else { return ReaderSettings() }
        do {
            return try IshiJSON.decode(ReaderSettings.self, from: data)
        } catch {
            Log.reader.error(
                "reader settings could not be read, using defaults: \(String(describing: error), privacy: .public)"
            )
            return ReaderSettings()
        }
    }

    public func save(_ settings: ReaderSettings, isComic: Bool = false) {
        do {
            defaults.set(try IshiJSON.encode(settings), forKey: key(isComic))
        } catch {
            Log.reader.error(
                "reader settings could not be written: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// Both blobs. Part of a sign-out, so the next user on a shared device does not inherit a
    /// reading theme -- the same reasoning as ``AppPreferences/clear()``.
    public func clear() {
        for key in [Keys.epub, Keys.comic] {
            defaults.removeObject(forKey: key)
        }
    }

    private func key(_ isComic: Bool) -> String {
        isComic ? Keys.comic : Keys.epub
    }
}
