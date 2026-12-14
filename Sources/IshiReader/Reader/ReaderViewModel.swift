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
/// **Scope.** Annotations are Phase 4 and comics are Phase 7; both are noted at the call sites
/// they will touch. The chapter slider is the one piece of Android's reader chrome still missing
/// here, and it is deliberately last: it needs no page counts, having always navigated by the
/// coarse `totalProgression`.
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

    /// Whether the annotations panel is up. Settable for the same reason.
    public var isShowingAnnotations = false

    /// The chapter the reader is in, or nil when the book's own table of contents does not say.
    public private(set) var chapterTitle: String?

    /// Where the reader was before the last jump from the contents panel.
    ///
    /// Mirrors the website's `returnLocator` and Android's bar: set right before a jump, cleared
    /// once used or dismissed, and never on a timer. A jump from a contents panel is the one
    /// navigation a reader cannot undo by turning back a page, so it is the one that needs this.
    public private(set) var returnLocator: Locator?

    /// This book's annotations, once it is open. Nil before that and after a failure, exactly as
    /// the navigator is -- the two are built together.
    public private(set) var annotations: AnnotationsController?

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

    /// Real, layout-aware page numbers for this book at these settings.
    ///
    /// Nil until something is known, and in scrolled layout always: a continuous column has no
    /// pages to count. ``DynamicPageCount/isLoading`` separates "being measured" from "measured",
    /// which is what lets the footer show a ring rather than a number that is about to change.
    public private(set) var pageCount: DynamicPageCount?

    /// What the bar across the bottom of the page should say right now.
    ///
    /// Computed rather than stored: every input is already observed, and keeping a derived copy in
    /// step with five of them by hand is how a footer ends up a page behind.
    public var footer: ReaderFooter {
        let mode = storedSettings.positionDisplayMode
        let isLoading = ReaderPositionDisplay.isPageCountLoading(
            mode: mode,
            settings: storedSettings,
            locator: currentLocator,
            pageCount: pageCount
        )
        return ReaderFooter(
            text: isLoading ? nil : ReaderPositionDisplay.text(
                mode: mode,
                locator: currentLocator,
                totalPositions: totalPositions,
                pageCount: pageCount
            ),
            slots: mode == .custom
                ? ReaderPositionDisplay.slotTexts(
                    settings: storedSettings,
                    locator: currentLocator,
                    totalPositions: totalPositions,
                    pageCount: pageCount,
                    suppressPageCounts: isLoading
                )
                : nil,
            alignment: storedSettings.positionDisplayAlignment,
            isLoading: isLoading,
            loadingProgress: pageCount?.loadingProgress
        )
    }

    private let pageCounts: ExactPageCountRepository

    /// Turns viewport reports into page numbers. Rebuilt with the navigator, being keyed to the
    /// reading order.
    private var tracker: DynamicPageCountTracker?

    /// Every position Readium derived for this book, which is both what the scrub bar navigates by
    /// and -- as a count -- the coarse total the footer falls back to before a sweep has finished,
    /// and keeps for good in scrolled layout.
    private var publicationPositions: [Locator]?

    /// Readium's own coarse position count, which the panel's rows fall back to when no sweep
    /// has measured the book yet.
    public var totalPositions: Int? { publicationPositions?.count }

    /// Where the sweep's hidden navigators come from. Built alongside the reading navigator, or
    /// injected -- which is what lets the orchestration be tested with no web views at all.
    private var staging: (any SweepStaging)?
    private let injectedStaging: (any SweepStaging)?

    /// The one task every piece of sweep-related work runs on, in turn. Serialising them is not an
    /// optimisation: two sweeps sharing one set of measurers would drive the same navigators
    /// through two reading orders at once and record whichever reply landed last.
    private var sweepTask: Task<Void, Never>?

    /// The layout the current page counts belong to. Nil means nothing has been resolved yet, and
    /// is also how a forced recalculation gets past the "nothing has changed" guard.
    private var currentFingerprint: String?

    /// When the reader last turned a page, for the sweep's idle gate.
    private var lastNavigationAt = ContinuousClock.now

    /// Whether page numbers are off the table for the layout the reader is in.
    ///
    /// Needed because the tracker holds its last answer and ``publishPageCount()`` runs on every
    /// viewport report. Without this, a page turn in scrolled layout -- or on a device that could
    /// not build a measurer -- would put the previous paginated count straight back on screen, one
    /// report after it was cleared.
    private var pageCountsUnavailable = false

    private let loader: PublicationLoader
    private let positions: PositionRepository
    private let readerPreferences: ReaderPreferencesStore
    private let annotationsRepository: AnnotationsRepository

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
        readerPreferences: ReaderPreferencesStore,
        pageCounts: ExactPageCountRepository,
        annotations: AnnotationsRepository,
        staging: (any SweepStaging)? = nil
    ) {
        self.book = book
        self.loader = loader
        self.positions = positions
        self.readerPreferences = readerPreferences
        self.pageCounts = pageCounts
        self.annotationsRepository = annotations
        self.injectedStaging = staging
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

        tracker = DynamicPageCountTracker(readingOrder: publication.readingOrder)
        // The coarse count, which the footer shows until a sweep replaces it and keeps for good
        // in scrolled layout. Readium derives it from resource length rather than from layout, so
        // it costs nothing but is only ever an estimate of a page.
        publicationPositions = try? await publication.positions().get()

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
                    editingActions: ReaderSelectionActions.all,
                    contentInset: Self.contentInsets(addingVerticalMargin: storedSettings.verticalMargin),
                    decorationTemplates: HTMLDecorationTemplate.defaultTemplates(
                        alpha: Self.decorationAlpha
                    )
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

            // The reading navigator hosts the sweep's hidden ones: it is a view controller that
            // is in a window whenever the reader is looking at it, and nothing renders outside
            // one. Rebuilt with it, since it holds a reference to it.
            staging?.dismantle()
            staging = injectedStaging ?? NavigatorSweepStaging(
                publication: publication,
                host: navigator
            )

            // Kept across a rebuild -- a vertical margin change builds a second navigator, and
            // re-reading three lists from SQLite and the server to draw the same decorations again
            // would be work for nothing. It is re-attached instead.
            let annotations = self.annotations ?? AnnotationsController(
                repository: annotationsRepository,
                manifestURL: book.manifestURL,
                chapterTitleFor: { [weak self] locator in self?.chapters?.title(for: locator) }
            )
            self.annotations = annotations
            Task { await annotations.start(navigator: navigator) }

            self.navigator = navigator
        } catch {
            errorMessage = "This book couldn't be displayed."
            Log.reader.error("navigator failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Settings

    /// How strongly a highlight, note or bookmark is filled over the text it covers.
    ///
    /// Android's figure, and the reason it is a constant there is the reason it is one here: the
    /// decoration template renders a tinted decoration's background at *this* alpha and overrides
    /// whatever alpha channel the tint colour itself carries, so this is the only place the fill
    /// opacity can be set from. Until this was passed, the Swift toolkit's own default applied and
    /// the same five colours were fainter on this client than on the other two for no stated
    /// reason.
    private static let decorationAlpha = 0.45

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

        // Most of these settings reflow the page, which changes its page count. The fingerprint
        // decides whether that is actually true, so this is safe to call for any change -- a
        // theme switch computes the same fingerprint and stops there.
        resolvePageCountsIfNeeded()
    }

    /// Back to the publisher's own styling, everywhere.
    public func resetSettings() {
        settings = ReaderSettings()
    }

    public func retry() async {
        sweepTask?.cancel()
        sweepTask = nil
        staging?.dismantle()
        staging = nil
        navigator = nil
        publication = nil
        pageTurns = nil
        currentLocator = nil
        returnLocator = nil
        tracker = nil
        pageCount = nil
        publicationPositions = nil
        scrubFraction = nil
        currentFingerprint = nil
        pageCountsUnavailable = false
        await load()
    }

    // MARK: - Selection actions

    /// Opens the colour card for the passage the reader selected.
    public func beginHighlight(for selection: Selection) {
        annotations?.beginHighlight(at: selection.locator, frame: selection.frame)
    }

    public func addBookmark(at locator: Locator) async {
        await annotations?.addBookmark(at: locator)
    }

    /// Opens an empty note on the selected passage, carrying the passage with it.
    public func beginNote(for selection: Selection) {
        annotations?.beginNote(at: selection.locator, quote: selection.locator.text.highlight)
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

    /// Jumps to an annotation and blinks it.
    ///
    /// The blink is not decoration. An annotation on the page the reader is already looking at
    /// resolves to a position they can already see, so without it a successful jump and one that
    /// silently failed look exactly alike. The return bar is set for the same reason it is set
    /// from the contents panel: a jump is the one navigation that cannot be undone by turning
    /// back a page.
    public func go(to locator: Locator) async {
        guard let navigator else { return }

        returnLocator = currentLocator
        isShowingAnnotations = false
        _ = await navigator.go(to: locator)
        annotations?.flashLocator(locator)
    }

    /// The chapter a locator falls in, for panel rows stored without one. Distinct from
    /// ``chapterTitle``, which is the chapter the *reader* is in.
    public func chapterTitle(for locator: Locator) -> String? {
        chapters?.title(for: locator)
    }

    /// The panel's own "bookmark this page", which needs no selection.
    public func bookmarkCurrentPage() async {
        guard let currentLocator else { return }
        await annotations?.addBookmark(at: currentLocator)
    }

    // MARK: - Scrubbing

    /// Where the reader has dragged the scrub bar to, or nil when they are not dragging it.
    ///
    /// Settable because it is a slider binding. Nil rather than "wherever the book is" so that the
    /// two states are distinguishable: the label beside the slider shows the page being dragged
    /// *to* while a drag is in progress, and the page the book is actually on otherwise.
    public var scrubFraction: Double?

    /// Whether there is anything to scrub through. False until the book is open: Readium's
    /// position list is what the slider lands on, and a slider that cannot navigate is worse than
    /// no slider.
    public var canScrub: Bool {
        publicationPositions?.isEmpty == false
    }

    /// Where the slider's thumb sits -- the drag if there is one, otherwise the book's own
    /// progress.
    public var scrubValue: Double {
        scrubFraction ?? min(max(currentLocator?.locations.totalProgression ?? 0, 0), 1)
    }

    /// The percentage beside the slider, which prefers real pages over the slider's own position
    /// so it can never disagree with the footer just above it.
    public var scrubPercentText: String {
        formatPercent(
            ReaderPositionDisplay.scrubPercentFraction(
                sliderValue: scrubValue,
                draggingTo: scrubFraction.flatMap(scrubTarget(at:)),
                pageCount: pageCount
            )
        )
    }

    public func scrub(to fraction: Double) {
        scrubFraction = min(max(fraction, 0), 1)
    }

    /// Navigates to wherever the reader let go.
    ///
    /// On release only, never per tick: each tick would be a navigation, and dragging across a
    /// book would queue hundreds of them. The same reason Android only navigates in
    /// `onValueChangeFinished`.
    ///
    /// **No return-to-position bar, unlike a jump from the contents panel.** That bar exists for a
    /// navigation the reader cannot undo by turning back a page; a scrub is a continuous gesture
    /// they watched the percentage during and can reverse by scrubbing back. Android draws the
    /// same line -- it records a return point for the contents and annotation panels and not for
    /// this.
    public func commitScrub() async {
        defer { scrubFraction = nil }

        guard let navigator, let fraction = scrubFraction, let target = scrubTarget(at: fraction) else {
            return
        }
        _ = await navigator.go(to: target, options: NavigatorGoOptions(animated: false))
    }

    /// The concrete position a fraction of the way through the book.
    private func scrubTarget(at fraction: Double) -> Locator? {
        guard
            let publicationPositions,
            let index = ReaderPositionDisplay.positionIndex(
                for: fraction,
                count: publicationPositions.count
            )
        else {
            return nil
        }
        return publicationPositions[index]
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

    // MARK: - Page counts

    /// How long the reader has to be still before the sweep will measure another resource.
    ///
    /// Measuring is rendering, and it competes with the page the reader is actually looking at for
    /// the main thread. Re-checked rather than slept through: every page turn pushes
    /// ``lastNavigationAt`` forward, so a reader turning pages steadily holds the sweep off until
    /// they settle rather than getting a stutter every two seconds.
    private static let sweepIdleThreshold: Duration = .seconds(2)

    /// Starts resolving the page count if the layout it would be measured against has changed.
    ///
    /// Called on every viewport change, so the cheap part is synchronous: compute the fingerprint,
    /// compare, and do nothing when it matches -- which is the common case, since turning a page
    /// does not change the layout. The first viewport is also the first proof the navigator has a
    /// frame, which is what makes this the right trigger rather than ``load()``: a fingerprint
    /// taken before layout would describe a zero-sized screen, and the answer would be cached
    /// under it.
    private func resolvePageCountsIfNeeded() {
        // A scrolled resource is one continuous column, so its viewport covers all of it and every
        // count is 1. Nothing to measure -- and any counts from a previous paginated session
        // describe a layout the reader is no longer looking at, so they go too and the footer
        // falls back to the coarse positions until paginated layout comes back.
        guard storedSettings.layout != .scrolled else {
            guard !pageCountsUnavailable else { return }
            sweepTask?.cancel()
            staging?.dismantle()
            currentFingerprint = nil
            pageCountsUnavailable = true
            pageCount = nil
            return
        }

        guard let size = staging?.contentSize else { return }
        let fingerprint = storedSettings.layoutFingerprint(
            width: size.width,
            height: size.height
        )
        guard fingerprint != currentFingerprint else { return }

        // Claimed here, synchronously, rather than inside the task: several viewport reports
        // arrive for one layout change, and a fingerprint claimed after an await would let every
        // one of them enqueue the same sweep.
        currentFingerprint = fingerprint
        pageCountsUnavailable = false
        tracker?.markLoading()
        publishPageCount()

        enqueueSweepWork { [weak self] in
            guard let self else { return }
            await self.resolvePageCounts(fingerprint: fingerprint, size: size)
        }
    }

    /// Runs one piece of sweep work after whatever was already queued, cancelling that first.
    ///
    /// The queue is the whole concurrency story for this feature. Android uses a mutex and
    /// re-checks the fingerprint after acquiring it; chaining the tasks gets the same guarantee
    /// without a lock, on an actor that is already serial.
    private func enqueueSweepWork(_ work: @escaping @MainActor () async -> Void) {
        let previous = sweepTask
        previous?.cancel()
        sweepTask = Task {
            await previous?.value
            // A newer change may have superseded this one before it ever got a turn.
            guard !Task.isCancelled else { return }
            await work()
        }
    }

    private func resolvePageCounts(fingerprint: String, size: CGSize) async {
        guard let publication, let tracker, let staging else { return }

        let key = ExactPageCountRepository.cacheKey(
            manifestURL: book.manifestURL,
            fingerprint: fingerprint
        )

        if let cached = await pageCounts.counts(forKey: key) {
            // A newer fingerprint may have won while this read was in flight, in which case these
            // counts describe a layout nobody is looking at.
            guard currentFingerprint == fingerprint else { return }
            tracker.apply(countsByHref: cached)
            publishPageCount()
            saveExactPercent()
            return
        }

        await sweepPageCounts(
            publication: publication,
            tracker: tracker,
            staging: staging,
            key: key,
            fingerprint: fingerprint
        )
    }

    private func sweepPageCounts(
        publication: Publication,
        tracker: DynamicPageCountTracker,
        staging: any SweepStaging,
        key: String,
        fingerprint: String
    ) async {
        let measurers = staging.makeMeasurers(
            count: NavigatorSweepStaging.recommendedMeasurerCount,
            preferences: storedSettings.toEPUBPreferences()
        )
        guard !measurers.isEmpty else {
            // Nothing can be measured, so stop claiming to be measuring: the footer falls back to
            // the coarse count rather than spinning for the rest of the session.
            Log.reader.error("no sweep measurers could be built; keeping the coarse page count")
            // The fingerprint stays claimed: retrying on every page turn would build nothing,
            // over and over, for the rest of the session. A real layout change still gets a fresh
            // attempt, which is the only thing that could plausibly succeed where this failed.
            pageCountsUnavailable = true
            pageCount = nil
            return
        }

        // A sweep of a long book takes minutes and leaving the book cancels it, so pick up
        // whatever an earlier attempt at this exact book and layout already measured. Nothing is
        // ever *shown* from a partial -- the total would be short by however much is unmeasured --
        // it only seeds the sweep and its progress.
        var resumeFrom = await pageCounts.partialCounts(forKey: key) ?? [:]

        // The resource on screen has already measured itself, for free, through the same viewport
        // reports that drive the live page number. One fewer render, and it is the one resource
        // whose measurement would have been most disruptive to take.
        if let measured = tracker.measuredCurrentResource {
            resumeFrom[measured.href] = measured.pages
        }

        guard currentFingerprint == fingerprint else { return }

        let counts = await PageCountSweeper(readingOrder: publication.readingOrder).sweep(
            measurers: measurers,
            previouslyMeasured: resumeFrom,
            awaitIdle: { [weak self] in
                guard let self else { return }
                await self.awaitReaderIdle()
            },
            onProgress: { [weak self] completed, total in
                guard let self else { return }
                self.tracker?.reportProgress(completed: completed, total: total)
                self.publishPageCount()
            },
            onCheckpoint: { [pageCounts] measured in
                await pageCounts.savePartial(measured, forKey: key)
            }
        )

        staging.dismantle()

        // **The cancellation check is load-bearing.** A cancelled sweep returns what it managed to
        // measure, which is a *partial* answer -- and writing that into the completed row would
        // leave this book with a page count permanently short by whatever was left, and nothing to
        // ever correct it. The sweeper's own final flush has already stored the same counts as a
        // partial, so leaving the book costs the completed row and nothing else.
        guard !Task.isCancelled, currentFingerprint == fingerprint else { return }

        await pageCounts.save(counts, forKey: key)
        // The resume checkpoint has served its purpose: the same counts now live in the completed
        // row, which the cache read above finds without a sweep at all.
        await pageCounts.clearPartial(forKey: key)

        guard currentFingerprint == fingerprint else { return }
        tracker.apply(countsByHref: counts)
        publishPageCount()
        saveExactPercent()
    }

    /// Suspends until the reader has been still long enough that measuring will not compete with
    /// the page they are reading.
    private func awaitReaderIdle() async {
        while !Task.isCancelled {
            let remaining = Self.sweepIdleThreshold - (ContinuousClock.now - lastNavigationAt)
            guard remaining > .zero else { return }
            try? await Task.sleep(for: remaining)
        }
    }

    private func publishPageCount() {
        guard !pageCountsUnavailable else { return }
        pageCount = tracker?.state
    }

    /// Throws this book's page counts away and measures it again.
    ///
    /// The only way out of two states that cannot correct themselves: a count left wrong by a
    /// sweep that gave up on some resource, and a cached progress percentage sitting behind the
    /// reader's real position. Both are cache entries under a fingerprint that has not changed, so
    /// nothing recomputes them on its own.
    public func recalculatePageCounts() {
        guard storedSettings.layout != .scrolled else { return }

        enqueueSweepWork { [weak self] in
            guard let self else { return }
            await self.pageCounts.deleteAll(manifestURL: self.book.manifestURL)
            await self.positions.clearExactPercent(manifestURL: self.book.manifestURL)

            // Both caches are gone, so the guard that normally skips an unchanged layout has to go
            // with them -- it is the only thing that would stop the fresh sweep.
            self.currentFingerprint = nil
            self.pageCountsUnavailable = false
            self.tracker?.markLoading()
            self.publishPageCount()

            guard let size = self.staging?.contentSize else { return }
            let fingerprint = self.storedSettings.layoutFingerprint(
                width: size.width,
                height: size.height
            )
            self.currentFingerprint = fingerprint
            await self.resolvePageCounts(fingerprint: fingerprint, size: size)
        }
    }

    /// Stops a sweep and gives its web views back.
    ///
    /// Called when the reader leaves the app, or when the system warns about memory. Several
    /// hidden `WKWebView`s on top of the one being read is real memory, and iOS answers pressure
    /// by killing the app rather than by slowing it down -- which, for a reader, means losing
    /// their place. Nothing measured is lost: the sweeper checkpoints as it goes and flushes once
    /// more on the way out, so resuming picks up from there.
    public func suspendSweep() {
        guard sweepTask != nil || staging != nil else { return }
        sweepTask?.cancel()
        staging?.dismantle()
        // Cleared so that returning re-resolves: the completed row will still be missing, and the
        // partial one will be found and resumed from.
        currentFingerprint = nil
    }

    /// Waits for the queued page-count work to finish.
    ///
    /// Not internal to spare the screen a call it does not need -- it never waits for this, since
    /// the footer simply shows a ring until the counts land. It exists because every part of this
    /// feature is a task chained behind the last, and a test that could not wait for the chain
    /// would be asserting on whichever moment it happened to catch.
    func flushPageCounts() async {
        await sweepTask?.value
    }

    /// Picks a suspended sweep back up, if anything is left to measure.
    public func resumeSweep() {
        resolvePageCountsIfNeeded()
    }

    /// Caches the page-accurate progress percentage alongside the reader's position.
    ///
    /// Strictly the real one: ``ReaderPositionDisplay/exactPageFraction(pageCount:locator:)``
    /// refuses the coarse fallback, so a figure derived from `positions()` is never cached as
    /// though it came from a finished sweep. It would then be indistinguishable from the locator's
    /// own progression for as long as it sat there.
    private func saveExactPercent() {
        guard
            let currentLocator,
            let fraction = ReaderPositionDisplay.exactPageFraction(
                pageCount: pageCount,
                locator: currentLocator
            )
        else {
            return
        }

        let percent = roundPercent(fraction)
        Task { [positions, manifestURL = book.manifestURL] in
            await positions.saveExactPercent(manifestURL: manifestURL, percent: percent)
        }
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

        saveExactPercent()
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
        // Only when the resource itself changes. The navigator replays a group's decorations for
        // a spread when that spread loads, so this covers the narrower case of one submitted
        // while a spread was mid-load -- and doing it on every page turn would rewrite every
        // decoration on the page for nothing.
        if currentLocator?.href != locator.href {
            annotations?.reapplyDecorations()
        }
        currentLocator = locator
        chapterTitle = chapters?.title(for: locator)
        // Pushes the sweep's idle gate forward, so a reader turning pages steadily is never
        // competing with a measurement for the main thread.
        lastNavigationAt = ContinuousClock.now
        save(locator)
    }

    /// Every relayout of the resource on screen, with the range of it that is visible.
    ///
    /// This is the callback that replaces Android's `PaginationListener`, and it carries more:
    /// the width of the visible progression range is the reciprocal of the resource's page count,
    /// so the resource being read measures itself as a side effect of being read.
    ///
    /// It is also the first proof that the navigator has a frame, which is why the page-count
    /// resolution is triggered from here rather than from ``load()``.
    public func navigator(
        _ navigator: any ViewportObservingNavigator,
        viewportDidChange viewport: NavigatorViewport?
    ) {
        tracker?.viewportDidChange(viewport)
        publishPageCount()
        resolvePageCountsIfNeeded()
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
        settings: ReaderSettings = ReaderSettings(),
        pageCount: DynamicPageCount? = nil,
        locator: Locator? = nil,
        positions: [Locator] = []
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
            ),
            pageCounts: ExactPageCountRepository(database: database),
            annotations: AnnotationsRepository(api: api, database: database)
        )
        model.storedSettings = settings
        model.isLoading = isLoading
        model.errorMessage = errorMessage
        model.isChromeVisible = isChromeVisible
        model.chapterTitle = chapterTitle
        model.tableOfContents = tableOfContents
        model.pageCount = pageCount
        model.currentLocator = locator
        model.publicationPositions = positions.isEmpty ? nil : positions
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
