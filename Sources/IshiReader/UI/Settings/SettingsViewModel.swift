import Foundation
import Observation

/// The settings drawer's state: theme, accent, cover size, and Home's shelf order and visibility.
///
/// These live in the server's library-prefs blob rather than on the device, so they follow the
/// user to every client. Held at the app level, not per screen, because every screen reads them.
@MainActor
@Observable
public final class SettingsViewModel {

    public private(set) var settings = AppSettings()

    private let libraryPrefs: LibraryPrefsRepository
    private var patchTask: Task<Void, Never>?

    public init(libraryPrefs: LibraryPrefsRepository) {
        self.libraryPrefs = libraryPrefs
    }

    /// Fetches the stored settings.
    ///
    /// Called again after sign-in, not only at launch: this is built before the login screen
    /// runs, so a first fetch would race `APIClient.configure` and quietly fall back to the
    /// defaults -- which would then stick for the rest of the process, since this object outlives
    /// the login screen.
    public func reload() async {
        settings = await libraryPrefs.settings()
    }

    public func setTheme(_ mode: ThemeMode) {
        var updated = settings
        updated.theme = mode
        apply(updated)
    }

    public func setAccentColor(_ hex: String?) {
        var updated = settings
        updated.accentColor = hex
        apply(updated)
    }

    public func setCoverSize(_ size: CoverSize) {
        var updated = settings
        updated.coverSize = size
        apply(updated)
    }

    public func setShelfVisible(_ id: HomeShelfID, _ visible: Bool) {
        var updated = settings
        updated.shelfVisibility[id] = visible
        apply(updated)
    }

    /// Moves a shelf one place in Home's order. A step rather than a drag: there are four shelves,
    /// and a drag gesture would patch on every row crossed.
    public func moveShelf(_ id: HomeShelfID, by delta: Int) {
        var order = settings.shelfOrder
        guard let from = order.firstIndex(of: id) else { return }
        let to = min(max(0, from + delta), order.count - 1)
        guard from != to else { return }

        order.remove(at: from)
        order.insert(id, at: to)

        var updated = settings
        updated.shelfOrder = order
        apply(updated)
    }

    /// Local first, so a control responds instantly, then the patch.
    ///
    /// Patches are **serialised, and each one sends the latest settings** rather than the value
    /// that triggered it. The accent picker fires on every drag movement, so this matters: left
    /// to run concurrently, an earlier request can land *after* the final one and leave the
    /// server holding a colour the user only passed through -- invisible until the next launch,
    /// when that is what comes back. Cancelling the in-flight one instead is not enough, because
    /// a request already on the wire still completes and can still be the last to arrive.
    private func apply(_ updated: AppSettings) {
        settings = updated
        guard patchTask == nil else { return }  // the running drain will pick this up
        patchTask = Task { await drainPatches() }
    }

    private func drainPatches() async {
        defer { patchTask = nil }
        while true {
            let snapshot = settings
            await libraryPrefs.patchSettings(snapshot)
            // Anything changed while that was in flight is sent by the next turn of this loop,
            // so the last write always carries the final state.
            if settings == snapshot { return }
        }
    }

    /// Waits for any in-flight patch to finish.
    ///
    /// A test seam, and deliberately the only one: the patch is fire-and-forget precisely so no
    /// control ever waits on the network, which leaves a test nothing to await.
    public func waitForPatches() async {
        await patchTask?.value
    }
}

#if DEBUG
public extension SettingsViewModel {
    static func preview(_ settings: AppSettings = AppSettings()) -> SettingsViewModel {
        let database = try! IshiDatabase.inMemory()
        let api = APIClient()
        let model = SettingsViewModel(libraryPrefs: LibraryPrefsRepository(api: api, database: database))
        model.settings = settings
        return model
    }
}
#endif
