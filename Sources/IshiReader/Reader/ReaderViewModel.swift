import Foundation
import Observation
import UIKit
import ReadiumNavigator
import ReadiumShared

/// One open book.
///
/// Owns the `EPUBNavigatorViewController` rather than letting the SwiftUI wrapper build it, for
/// one concrete reason: the navigator's initialiser throws, and `makeUIViewController` cannot. A
/// representable that builds its own navigator either swallows that failure or crashes on it,
/// where here it becomes `errorMessage` like any other. The toolkit's own SwiftUI guide assembles
/// it this way too -- construct the navigator, then hand it to the wrapper.
///
/// **Scope.** What is left of Phase 3 is 3g: the dynamic page count and the exact-page sweeper,
/// which is also what unlocks the position footer and the chapter slider. Annotations are Phase 4
/// and comics are Phase 7; both are noted at the call sites they will touch.
@MainActor
@Observable
public final class ReaderViewModel {

    public let book: Book

    /// Nil until the book is open, and after a failure.
    public private(set) var navigator: EPUBNavigatorViewController?

    public private(set) var isLoading = true

    /// Shown in place of the book, with a retry. Failing to open a book is not a rare case here:
    /// the file has to be fetched from a self-hosted server first.
    public private(set) var errorMessage: String?

    /// The title bar and its close button.
    ///
    /// **Visible on open, unlike Android.** `ReaderActivity` calls `setChromeVisible(false)` and
    /// relies on the hardware back button being there regardless. iOS has no such affordance, and
    /// the navigator's web view consumes horizontal swipes -- so a reader that opened with no
    /// visible way out would leave the only exit to a tap the user has no reason to expect.
    public private(set) var isChromeVisible = true

    /// The contents panel's rows, flattened. Empty only before the book has opened.
    public private(set) var tableOfContents: [TOCEntry] = []

    /// Whether the contents panel is up. Settable, because it is a sheet binding.
    public var isShowingContents = false

    /// The chapter the reader is in, or nil when the book's own table of contents does not say.
    public private(set) var chapterTitle: String?

    /// Where the reader was before the last jump from the contents panel.
    ///
    /// Mirrors the website's `returnLocator` and Android's bar: set right before a jump, cleared
    /// once used or dismissed, and never on a timer. A jump from a contents panel is the one
    /// navigation a reader cannot undo by turning back a page, so it is the one that needs this.
    public private(set) var returnLocator: Locator?

    /// How the book is rendered. Writing it persists the change and pushes it to the navigator,
    /// so the settings sheet can bind straight to this and the page behind it updates as the
    /// reader drags a slider.
    ///
    /// A computed property over private storage rather than a stored one with a `didSet`:
    /// `@Observable` rewrites stored properties into computed ones of its own, which a property
    /// observer cannot coexist with. Reading through this getter still touches `storedSettings`,
    /// so observation tracks it either way.
    public var settings: ReaderSettings {
        get { storedSettings }
        set {
            guard newValue != storedSettings else { return }
            let previous = storedSettings
            storedSettings = newValue
            apply(newValue, previous: previous)
        }
    }

    /// Whether the settings sheet is up. Settable, because it is a sheet binding.
    public var isShowingSettings = false

    /// Whether anything has been changed from the defaults, so the sheet can offer Reset only
    /// when it would do something.
    public var isSettingsModified: Bool { storedSettings != ReaderSettings() }

    private var storedSettings = ReaderSettings()

    private let loader: PublicationLoader
    private let positions: PositionRepository
    private let readerPreferences: ReaderPreferencesStore

    /// Held because the navigator is given the publication rather than taking ownership of it,
    /// and because a vertical margin change rebuilds the navigator from it -- which is what keeps
    /// that rebuild free of a second download and a second parse.
    private var publication: Publication?

    /// Edge taps and arrow keys turn pages. Bound *before* the chrome observer so a tap in an
    /// edge zone turns the page and never also toggles the chrome: observers run in the order
    /// they were added, and one that handles an event cancels it for the rest.
    private var pageTurns: DirectionalNavigationAdapter?

    /// Built from the book's *real* table of contents, never the reading-order fallback the panel
    /// shows when there is none -- titling every page "Section 4" would be noise dressed up as
    /// information.
    private var chapters: ChapterTitleIndex?

    /// The last place the reader was, as this model saw it.
    ///
    /// Tracked here rather than read back off the navigator, which reports `nil` until its view
    /// has actually loaded whenever it was given no initial location -- so a jump out of the
    /// contents panel on a book opened for the first time would record nothing to return to, and
    /// the undo bar would silently not appear in exactly the case a reader is most likely to
    /// jump. Seeded from the resolved saved position, and kept current by `locationDidChange`.
    private var currentLocator: Locator?

    /// Serialises the saves so page turns cannot land out of order.
    ///
    /// Each one is a SQLite write behind an actor, and a locator change can arrive while the
    /// previous save is still in flight. Two unordered tasks would race to be the last writer,
    /// and the loser would be the page the reader is actually on.
    private var lastSave: Task<Void, Never>?

    public init(
        book: Book,
        loader: PublicationLoader,
        positions: PositionRepository,
        readerPreferences: ReaderPreferencesStore
    ) {
        self.book = book
        self.loader = loader
        self.positions = positions
        self.readerPreferences = readerPreferences
    }

    /// Fetches the book if this device does not have it, parses it, and builds the navigator.
    ///
    /// Safe to call again: a second call while a book is already open does nothing, so the
    /// screen's `.task` reappearing never rebuilds the navigator and loses the reader's place.
    public func load() async {
        guard navigator == nil else { return }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let publication: Publication
        do {
            publication = try await loader.open(manifestURL: book.manifestURL)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "This book couldn't be opened."
            Log.reader.error("open failed: \(String(describing: error), privacy: .public)")
            return
        }
        self.publication = publication

        let tocLinks = (try? await publication.tableOfContents().get()) ?? []
        let tocEntries = TOCEntry.flatten(tocLinks)
        chapters = ChapterTitleIndex(
            readingOrder: publication.readingOrder,
            tableOfContents: tocEntries
        )
        // An EPUB with no nav document at all leaves the panel listing resources rather than
        // opening empty: "Section 7 of 12" is still enough to get about with.
        tableOfContents = tocEntries.isEmpty
            ? TOCEntry.fromReadingOrder(publication.readingOrder)
            : tocEntries

        let initialLocation = await savedLocation(in: publication)
        currentLocator = initialLocation
        chapterTitle = initialLocation.flatMap { chapters?.title(for: $0) }

        storedSettings = readerPreferences.settings()

        build(for: publication, at: initialLocation)
    }

    /// Constructs the navigator and wires it up. Separate from ``load()`` because a vertical
    /// margin change rebuilds it -- see ``apply(_:previous:)`` -- and that must not re-download or
    /// re-parse the book.
    private func build(for publication: Publication, at location: Locator?) {
        do {
            let navigator = try EPUBNavigatorViewController(
                publication: publication,
                initialLocation: location,
                config: EPUBNavigatorViewController.Configuration(
                    preferences: storedSettings.toEPUBPreferences(),
                    contentInset: Self.contentInsets(addingVerticalMargin: storedSettings.verticalMargin)
                )
            )
            navigator.delegate = self

            let pageTurns = DirectionalNavigationAdapter()
            pageTurns.bind(to: navigator)
            self.pageTurns = pageTurns

            // Not a SwiftUI `.onTapGesture`: a touch modifier over the navigator stops the reader
            // being able to interact with the book at all. The toolkit's input observers are the
            // supported way in, and they also see what the page itself did with the event.
            navigator.addObserver(.tap { [weak self] _ in
                self?.toggleChrome()
                return true
            })

            self.navigator = navigator
        } catch {
            errorMessage = "This book couldn't be displayed."
            Log.reader.error("navigator failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Settings

    /// Readium's own default content insets, restated because adding to them means knowing them.
    ///
    /// They already include the safe area -- the navigator takes `max(windowSafeArea, configured)`
    /// -- and the toolkit's own comment says to keep them large enough that toggling the status
    /// bar does not shift the text. Which is exactly what this reader does on every tap, so these
    /// are the floor rather than a starting point to trim.
    private static let defaultContentInset: (compact: CGFloat, regular: CGFloat) = (34, 62)

    private static func contentInsets(
        addingVerticalMargin margin: Double
    ) -> [UIUserInterfaceSizeClass: EPUBContentInsets] {
        let extra = CGFloat(margin)
        return [
            .compact: (top: defaultContentInset.compact + extra, bottom: defaultContentInset.compact + extra),
            .regular: (top: defaultContentInset.regular + extra, bottom: defaultContentInset.regular + extra),
        ]
    }

    /// Persists a settings change and gets it on screen.
    ///
    /// Everything but the vertical margin goes through `submitPreferences`, which re-injects the
    /// CSS into the live web view and keeps the reader's position -- the sheet is a live preview of
    /// the page behind it.
    ///
    /// **The vertical margin cannot take that route, and the reason is specific.** It is not a
    /// Readium preference at all; it reaches the page as the navigator's content inset, which the
    /// spread views read in their own `applySettings()`. That runs when a spread *loads* (and when
    /// VoiceOver is toggled) -- `submitPreferences` does not reach it, and nothing public
    /// invalidates pagination on demand. So a submitted margin would sit there doing nothing until
    /// the reader happened to turn into a new resource. Rebuilding the navigator is the honest
    /// alternative: the publication is already parsed and the file is already local, so it costs a
    /// re-render rather than a re-download, and the reader lands on the same page.
    private func apply(_ settings: ReaderSettings, previous: ReaderSettings) {
        readerPreferences.save(settings)

        guard let navigator else { return }

        if settings.verticalMargin != previous.verticalMargin, let publication {
            self.navigator = nil
            pageTurns = nil
            build(for: publication, at: currentLocator)
        } else {
            navigator.submitPreferences(settings.toEPUBPreferences())
        }
    }

    /// Back to the publisher's own styling, everywhere.
    public func resetSettings() {
        settings = ReaderSettings()
    }

    public func retry() async {
        navigator = nil
        publication = nil
        pageTurns = nil
        currentLocator = nil
        returnLocator = nil
        await load()
    }

    public func toggleChrome() {
        isChromeVisible.toggle()
    }

    // MARK: - Contents

    /// Jumps to a chapter, remembering where the reader was so the jump can be undone.
    public func go(to entry: TOCEntry) async {
        guard let navigator else { return }

        returnLocator = currentLocator
        isShowingContents = false
        _ = await navigator.go(to: entry.link)
    }

    /// Back to wherever the last jump started from.
    public func returnToPreviousPosition() async {
        guard let navigator, let locator = returnLocator else { return }

        returnLocator = nil
        _ = await navigator.go(to: locator)
    }

    /// Clears the bar without navigating. Without this it sits over the text with no way to be
    /// rid of it short of using -- and so undoing -- the jump.
    public func dismissReturn() {
        returnLocator = nil
    }

    // MARK: - Position

    /// Where this book was last left off, resolved against this copy of it.
    ///
    /// `position(manifestURL:)` reconciles with the server first, so a page turned on the website
    /// or on the Android app is where this opens -- on the *first* open, not the second. It is
    /// time-boxed and local-first, so an unreachable server just means the local row wins.
    private func savedLocation(in publication: Publication) async -> Locator? {
        guard let stored = await positions.position(manifestURL: book.manifestURL) else {
            return nil
        }
        guard let locator = LocatorBridge.locator(from: stored) else {
            Log.reader.error("a stored position could not be read as a locator")
            return nil
        }
        return await LocatorBridge.resolve(locator, in: publication)
    }

    /// Saves every page turn, as Android does.
    ///
    /// Not debounced. `savePosition` is local-first -- one SQLite row, marked for the next sync,
    /// never waiting on the network -- and the cost of a dropped save is the thing this feature
    /// exists to prevent. The outbox drain is what batches the network side, in Phase 5.
    private func save(_ locator: Locator) {
        guard let json = LocatorBridge.json(from: locator) else { return }

        let previous = lastSave
        let manifestURL = book.manifestURL
        lastSave = Task { [positions] in
            await previous?.value
            await positions.savePosition(manifestURL: manifestURL, locator: json)
        }
    }

    /// Lets the screen wait for the writes before it goes away. Without it, closing the reader on
    /// the page just turned can outrun the save of that page.
    public func flushSaves() async {
        await lastSave?.value
    }
}

// MARK: - Navigator delegate

/// Only two of these are implemented. Every other requirement across `EPUBNavigatorDelegate` and
/// the three protocols it refines has a default -- except `presentError`, which does not and so
/// has to be written out even though its one case cannot arise here.
extension ReaderViewModel: EPUBNavigatorDelegate {

    /// Every page turn, every jump, and the initial location once it has settled. This is the
    /// callback the toolkit's own documentation points at for saving the last read page.
    public func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        currentLocator = locator
        chapterTitle = chapters?.title(for: locator)
        save(locator)
    }

    /// `NavigatorError` has exactly one case, `copyForbidden`, raised when a DRM licence refuses a
    /// copy. Ishi-Read serves a user their own unprotected files, so there is nothing to show --
    /// but the protocol has no default for this one, and swallowing it silently without saying
    /// why would read as an oversight.
    public func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
        Log.reader.error("navigator error: \(String(describing: error), privacy: .public)")
    }
}

#if DEBUG
public extension ReaderViewModel {
    /// A model in a fixed state, with nothing to load. Lets the screenshot harness capture the
    /// states that are pure SwiftUI -- which is all of them except the book itself, since a web
    /// view's content cannot be rendered by that harness.
    static func preview(
        book: Book = BookDetailViewModel.previewBook,
        isLoading: Bool = false,
        errorMessage: String? = nil,
        isChromeVisible: Bool = true,
        chapterTitle: String? = nil,
        tableOfContents: [TOCEntry] = [],
        showsReturn: Bool = false,
        settings: ReaderSettings = ReaderSettings()
    ) -> ReaderViewModel {
        let api = APIClient()
        let database = try! IshiDatabase.inMemory()
        let model = ReaderViewModel(
            book: book,
            loader: PublicationLoader(downloads: BookDownloadRepository(api: api)),
            positions: PositionRepository(api: api, database: database),
            // A store over its own volatile suite, so a screenshot run cannot write a theme into
            // the simulator's real defaults and leak into the next case.
            readerPreferences: ReaderPreferencesStore(
                defaults: UserDefaults(suiteName: "preview.reader.\(UUID().uuidString)") ?? .standard
            )
        )
        model.storedSettings = settings
        model.isLoading = isLoading
        model.errorMessage = errorMessage
        model.isChromeVisible = isChromeVisible
        model.chapterTitle = chapterTitle
        model.tableOfContents = tableOfContents
        if showsReturn {
            model.returnLocator = Locator(
                href: AnyURL(string: "OEBPS/chapter-1.xhtml")!,
                mediaType: .xhtml
            )
        }
        return model
    }

    /// A nested table of contents, for the panel's indenting.
    nonisolated static var previewContents: [TOCEntry] {
        TOCEntry.flatten([
            Link(href: "OEBPS/cover.xhtml", title: "Cover"),
            Link(
                href: "OEBPS/part-1.xhtml",
                title: "Part One: A Chapter Title Long Enough To Wrap Onto A Second Line",
                children: [
                    Link(href: "OEBPS/chapter-1.xhtml", title: "1. The Beginning"),
                    Link(
                        href: "OEBPS/chapter-2.xhtml",
                        title: "2. A Complication",
                        children: [Link(href: "OEBPS/chapter-2a.xhtml", title: "An Aside")]
                    ),
                ]
            ),
            Link(href: "OEBPS/part-2.xhtml", title: "Part Two"),
            Link(href: "OEBPS/notes.xhtml", title: "Notes"),
        ])
    }
}
#endif
