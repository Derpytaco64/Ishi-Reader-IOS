import SwiftUI

/// The four top-level destinations.
public enum MainTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case home
    case library
    case series
    case shelves

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .library: return "Library"
        case .series: return "Series"
        case .shelves: return "Shelves"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house"
        case .library: return "books.vertical"
        case .series: return "square.stack"
        case .shelves: return "bookmark"
        }
    }
}

/// The signed-in app.
///
/// Android puts these four on a swipeable pager under a shared tab strip, with its own logo and
/// avatar row above it. This is a `TabView` with a bottom bar instead -- the iOS idiom, and the
/// one that gives per-tab navigation stacks for free. The consequence worth naming: the tabs here
/// do not swipe between each other, because a horizontal swipe inside the reader and the comic
/// viewer means something else entirely, and a shell that swipes would be fighting them.
///
/// Every tab's view model is created once, here, and lives as long as the session -- so switching
/// tabs keeps each one's scroll position, search text and selected series, exactly as the pager
/// does on Android.
public struct MainTabsScreen: View {

    private let environment: AppEnvironment
    private let onSignOut: () -> Void

    @State private var homeModel: HomeViewModel
    @State private var libraryModel: LibraryViewModel
    @State private var seriesModel: SeriesViewModel
    @State private var shelvesModel: ShelvesViewModel
    @State private var settingsModel: SettingsViewModel

    @State private var selectedTab: MainTab = .home
    /// A navigation stack per tab, so a book opened from Home and a book opened from a shelf each
    /// pop back where they came from. Held here rather than inside each tab so that jumping to a
    /// series can clear the stack it is leaving.
    @State private var paths: [MainTab: [Book]] = [:]
    @State private var isShowingSettings = false
    /// The book the reader is open on, if any. Held here rather than inside a tab so the reader
    /// covers the tab bar as well as the screen -- a page of text with a tab strip under it is
    /// not a reader.
    @State private var readingBook: Book?
    @State private var user: PublicUser?
    @State private var avatarURL: URL?
    @State private var serverURL: String?

    /// What every grid asks about a book before drawing it. One object for the whole shell: four
    /// screens draw covers and the answer is one directory listing.
    @State private var availability: BookAvailability
    @State private var migrationModel: MigrateBookDataViewModel
    @State private var activeDownloads: [DownloadProgress] = []
    @State private var isSyncing = false

    /// `enteredOffline` is deliberately not a parameter. Whether the library on screen came
    /// from the cache is something each repository fetch discovers for itself and reports as
    /// `isStale`, which is more accurate than the login screen's guess and is already what every
    /// screen's offline notice reads.
    public init(environment: AppEnvironment, onSignOut: @escaping () -> Void) {
        self.environment = environment
        self.onSignOut = onSignOut

        self._homeModel = State(
            initialValue: HomeViewModel(
                library: environment.library,
                positions: environment.positions,
                libraryPrefs: environment.libraryPrefs,
                api: environment.api
            )
        )
        self._libraryModel = State(
            initialValue: LibraryViewModel(library: environment.library, api: environment.api)
        )
        self._seriesModel = State(
            initialValue: SeriesViewModel(library: environment.library, api: environment.api)
        )
        self._shelvesModel = State(
            initialValue: ShelvesViewModel(
                library: environment.library,
                libraryPrefs: environment.libraryPrefs,
                api: environment.api
            )
        )
        self._settingsModel = State(
            initialValue: SettingsViewModel(libraryPrefs: environment.libraryPrefs)
        )
        self._migrationModel = State(
            initialValue: MigrateBookDataViewModel(
                library: environment.library,
                positions: environment.positions,
                annotations: environment.annotations,
                migration: environment.migration
            )
        )
        self._availability = State(
            initialValue: BookAvailability(
                downloads: environment.downloads,
                preferences: environment.preferences
            )
        )
    }

    private var settings: AppSettings { settingsModel.settings }

    private func path(for tab: MainTab) -> Binding<[Book]> {
        Binding(get: { paths[tab] ?? [] }, set: { paths[tab] = $0 })
    }

    public var body: some View {
        TabView(selection: $selectedTab) {
            ForEach(MainTab.allCases) { tab in
                TabStack(
                    environment: environment,
                    user: user,
                    avatarURL: avatarURL,
                    activeDownloads: activeDownloads,
                    isSyncing: isSyncing,
                    path: path(for: tab),
                    onOpenSettings: { isShowingSettings = true },
                    onOpenSeries: { book in
                        // Clear the stack being left behind: the detail screen it was pushed onto
                        // is about to be replaced by a different tab, and leaving it there means
                        // coming back later to a book the user has moved on from.
                        paths[tab] = []
                        openSeries(book)
                    },
                    onRead: { readingBook = $0 }
                ) {
                    screen(for: tab, onSelect: { paths[tab, default: []].append($0) })
                }
                .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                .tag(tab)
            }
        }
        .appSettings(settings)
        .bookAvailability(availability)
        .ishiTheme(mode: settings.theme, accentColor: settings.accentColor)
        .sheet(isPresented: $isShowingSettings) {
            SettingsSheet(
                model: settingsModel,
                user: user,
                avatarURL: avatarURL,
                serverURL: serverURL,
                downloads: environment.downloads,
                migration: migrationModel,
                onSignOut: onSignOut
            )
            .appSettings(settings)
            .bookAvailability(availability)
            .ishiTheme(mode: settings.theme, accentColor: settings.accentColor)
        }
        .fullScreenCover(item: $readingBook) { book in
            ReaderScreen(
                model: ReaderViewModel(
                    book: book,
                    loader: PublicationLoader(downloads: environment.downloads),
                    positions: environment.positions,
                    readerPreferences: environment.readerPreferences,
                    pageCounts: environment.pageCounts,
                    annotations: environment.annotations
                ),
                onClose: { readingBook = nil }
            )
            .appSettings(settings)
            .ishiTheme(mode: settings.theme, accentColor: settings.accentColor)
        }
        .task { await start() }
        // One watcher each, for the life of the shell. Both are actors publishing through an
        // `AsyncStream` rather than observable objects, because both are written to from off the
        // main actor -- a `URLSession` delegate queue and a background task respectively.
        .task {
            for await downloads in await environment.downloads.downloads() {
                activeDownloads = downloads
                // A download that has just finished is a book that is now available offline --
                // which is also the moment to fetch everything that book's screens will want
                // when there is no longer a server to ask.
                if downloads.isEmpty {
                    await refreshAvailability()
                    Task { await environment.prefetcher.prefetchAllDownloaded() }
                }
            }
        }
        .task {
            for await syncing in await environment.sync.activity() {
                isSyncing = syncing
            }
        }
        .onChange(of: libraryModel.allBooks) { _, books in
            Task { await availability.refresh(for: books) }
        }
        .onChange(of: libraryModel.isStale) { _, isStale in
            availability.isOffline = isStale
        }
    }

    private func refreshAvailability() async {
        await availability.refresh(for: libraryModel.allBooks)
    }

    @ViewBuilder
    private func screen(for tab: MainTab, onSelect: @escaping (Book) -> Void) -> some View {
        switch tab {
        case .home:
            HomeScreen(model: homeModel, settings: settings, onSelect: onSelect)
        case .library:
            LibraryScreen(model: libraryModel, coverSize: settings.coverSize, onSelect: onSelect)
        case .series:
            SeriesScreen(model: seriesModel, coverSize: settings.coverSize, onSelect: onSelect)
        case .shelves:
            ShelvesScreen(model: shelvesModel, coverSize: settings.coverSize, onSelect: onSelect)
        }
    }

    /// Reads the settings and the signed-in user once per session.
    ///
    /// The settings fetch has to happen *here* rather than wherever `SettingsViewModel` was
    /// built: the login screen configures the API client, so anything fetched before that would
    /// quietly get the defaults and keep them for the rest of the process.
    private func start() async {
        serverURL = environment.preferences.serverURL
        await settingsModel.reload()

        // Written out rather than as `current?.user ?? (try? await ...)`: the right-hand side of
        // `??` is a non-async autoclosure, so an await there does not compile. The same trap as
        // XCTAssert's arguments, and worth naming twice.
        if let current = try? await environment.auth.fetchCurrentUser() {
            user = current.user
        } else {
            user = try? await environment.auth.cachedUser()
        }
        if let path = user?.avatarUrl, !path.isEmpty {
            avatarURL = await environment.api.absoluteURL(forServerPath: path)
        }
    }

    /// Jumps from a book to its series, which means changing tab as well as selection -- the
    /// series view is a tab, not something pushed on top of wherever the user was.
    private func openSeries(_ book: Book) {
        seriesModel.select(seriesOf: book)
        selectedTab = .series
    }
}

/// One tab's navigation stack: the screen, the shared top-bar buttons, and the push to a book.
///
/// A stack per tab rather than one shared one, so a book opened from Home and a book opened from
/// a shelf each pop back where they came from.
private struct TabStack<Content: View>: View {

    let environment: AppEnvironment
    let user: PublicUser?
    let avatarURL: URL?
    let activeDownloads: [DownloadProgress]
    let isSyncing: Bool
    @Binding var path: [Book]
    let onOpenSettings: () -> Void
    let onOpenSeries: (Book) -> Void
    let onRead: (Book) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack(path: $path) {
            content()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: onOpenSettings) {
                            ActivityRings(downloads: activeDownloads, isSyncing: isSyncing) {
                                AvatarCircle(
                                    name: user?.displayName ?? "?",
                                    url: avatarURL,
                                    diameter: 28
                                )
                            }
                        }
                        .accessibilityLabel("Settings")
                    }
                }
                .navigationDestination(for: Book.self) { book in
                    BookDetailScreen(
                        model: BookDetailViewModel(
                            book: book,
                            positions: environment.positions,
                            annotations: environment.annotations,
                            api: environment.api
                        ),
                        // Audiobooks stay disabled: the player is Phase 6, and the detail
                        // screen says so where this is nil.
                        onRead: book.isAudiobook ? nil : onRead,
                        onOpenSeries: book.series == nil ? nil : onOpenSeries
                    )
                }
        }
    }
}
