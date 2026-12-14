import Foundation

/// Everything long-lived, built once at launch.
///
/// Android gets this through a `ViewModelProvider.Factory` per screen; here one value is created
/// in the `App` and handed down, which keeps the wiring in a single readable place and lets tests
/// assemble the same graph against an in-memory database.
///
/// Not main-actor-isolated: nothing it holds is, so requiring the main actor would only make it
/// awkward to build from `App`'s stored-property initialiser.
public final class AppEnvironment {

    public let preferences: AppPreferences
    public let readerPreferences: ReaderPreferencesStore
    public let api: APIClient
    public let database: IshiDatabase

    public let auth: AuthRepository
    public let library: LibraryRepository
    public let libraryPrefs: LibraryPrefsRepository
    public let positions: PositionRepository
    public let downloads: BookDownloadRepository
    public let pageCounts: ExactPageCountRepository
    public let annotations: AnnotationsRepository

    /// The one thing that drains the outboxes. Everything else queues; nothing else pushes on a
    /// schedule.
    public let sync: SyncCoordinator

    /// Seeds a downloaded book's caches while there is still a server to seed them from.
    public let prefetcher: LibraryMetadataPrefetcher

    /// Moves one book's data onto another entry. Rarely used and never automatic.
    public let migration: BookMigrationRepository

    public init(
        preferences: AppPreferences,
        readerPreferences: ReaderPreferencesStore = ReaderPreferencesStore(),
        api: APIClient,
        database: IshiDatabase
    ) {
        self.preferences = preferences
        self.readerPreferences = readerPreferences
        self.api = api
        self.database = database
        self.auth = AuthRepository(api: api, database: database)
        self.library = LibraryRepository(api: api, database: database)
        self.downloads = BookDownloadRepository(api: api)
        self.pageCounts = ExactPageCountRepository(database: database)

        // The three that queue writes are held as locals first: `self` is not fully initialised
        // until `sync` is, so the coordinator's own list cannot read them back off `self`.
        let libraryPrefs = LibraryPrefsRepository(api: api, database: database)
        let positions = PositionRepository(api: api, database: database)
        let annotations = AnnotationsRepository(api: api, database: database)
        self.libraryPrefs = libraryPrefs
        self.positions = positions
        self.annotations = annotations
        // Ordered by what a reader would miss most if the process were cut off halfway through a
        // pass -- a background task gets no promise about how long it has. A position is where
        // someone is in a book; an annotation is something they wrote; the prefs patch is an
        // accent colour and a shelf order.
        self.sync = SyncCoordinator(
            api: api,
            drains: [positions, annotations, libraryPrefs]
        )
        self.migration = BookMigrationRepository(api: api)
        self.prefetcher = LibraryMetadataPrefetcher(
            library: self.library,
            downloads: self.downloads,
            positions: positions,
            annotations: annotations
        )
    }

    /// The real graph, for the running app.
    ///
    /// A database that will not open falls back to an in-memory one rather than crashing. That is
    /// a deliberate trade: the app loses its offline cache for the session, which is bad, but a
    /// sideloaded app that crashes on launch is unrecoverable for the person holding the phone --
    /// there is no debugger, no console, and no way to tell a corrupt database from a broken
    /// build. Degrading loudly in the log beats a crash loop.
    public static func live() -> AppEnvironment {
        let database: IshiDatabase
        do {
            database = try IshiDatabase.openDefault()
        } catch {
            Log.database.error(
                "could not open the database, running without an offline cache: \(String(describing: error), privacy: .public)"
            )
            // If even an in-memory database fails, something is wrong that no fallback can fix.
            database = try! IshiDatabase.inMemory()
        }

        // The saved server URL is deliberately *not* restored here. `APIClient.configure` is
        // actor-isolated and this is synchronous, so restoring it would mean an unordered `Task`
        // racing the first screen's own configure call. `LoginViewModel` reads the saved URL and
        // configures the client as its first action instead, which is ordered and testable.
        return AppEnvironment(
            preferences: AppPreferences(),
            api: APIClient(),
            database: database
        )
    }
}
