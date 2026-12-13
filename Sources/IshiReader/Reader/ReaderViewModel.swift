import Foundation
import Observation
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
/// **Scope.** This phase gets the book on screen and the chrome out of the way. Position
/// save/restore is 3d, so this opens at the beginning every time and writes nothing back; the TOC
/// is 3e; mapping the app's reader settings onto `EPUBPreferences` is 3f. Each is noted at its own
/// call site.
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

    private let loader: PublicationLoader
    private let positions: PositionRepository

    /// Held for 3e (the TOC reads `tableOfContents`) and because the navigator is given the
    /// publication rather than taking ownership of it.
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

    public init(book: Book, loader: PublicationLoader, positions: PositionRepository) {
        self.book = book
        self.loader = loader
        self.positions = positions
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

        do {
            // Default preferences and default content insets. The insets matter: Readium's own
            // defaults (34pt compact, 62pt regular) already include the safe area and are
            // deliberately large enough that toggling the status bar does not shift the text, so
            // overriding them is how a reader ends up with a jump on every tap.
            let navigator = try EPUBNavigatorViewController(
                publication: publication,
                initialLocation: initialLocation,
                config: EPUBNavigatorViewController.Configuration()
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
        showsReturn: Bool = false
    ) -> ReaderViewModel {
        let api = APIClient()
        let database = try! IshiDatabase.inMemory()
        let model = ReaderViewModel(
            book: book,
            loader: PublicationLoader(downloads: BookDownloadRepository(api: api)),
            positions: PositionRepository(api: api, database: database)
        )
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
