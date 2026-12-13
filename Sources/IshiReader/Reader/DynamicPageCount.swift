import Foundation
import ReadiumNavigator
import ReadiumShared

/// A page count that means what a reader thinks it means.
///
/// Distinct from the `position`/`totalPositions` pair the app already stores, which is an index
/// into `Publication.positions()` -- fixed ~1024-character content chunks, unrelated to anything
/// rendered. This is real on-screen pages under the *current* font, margin and column settings,
/// and it changes when those do.
///
/// `resourceStartPages` mirrors the website's `resourcePages`, and exists so that page numbers
/// shown anywhere else in the app -- a contents row, an annotation (Phase 4) -- agree with the
/// footer rather than each being derived separately. Keyed by fragment-free href *string*, for
/// the same reason ``ChapterTitleIndex`` is: `AnyURL`'s `==` is a strict comparison of the raw
/// string and is deprecated here precisely because that is all it is.
///
/// `isLoading` stays true until real swept counts arrive. There is deliberately no partial
/// number to show in the meantime: the Android build used to estimate unvisited chapters from a
/// ratio observed among the chapters the reader happened to visit, and the same book at the same
/// settings reported anywhere from ~520 to ~730 pages depending on the order they were opened in.
/// A spinner is honest; a number that moves on its own is not.
public struct DynamicPageCount: Equatable, Sendable {

    public var isLoading: Bool
    /// How far a sweep has got, 0-1, or nil when that is not yet known -- during the cache
    /// lookup that precedes a sweep, say. Consumers fall back to an indeterminate spinner.
    public var loadingProgress: Double?

    public var currentPage: Int?
    public var totalPages: Int?

    /// Each reading-order resource's 1-based first page.
    public var resourceStartPages: [String: Int]
    /// How many pages each resource spans, so a locator's within-resource progression can be
    /// placed on a specific page rather than on its chapter's first one.
    public var resourcePageCounts: [String: Int]

    /// 1-based page within the current chapter alone, and that chapter's own span.
    public var currentChapterPage: Int?
    public var currentChapterTotalPages: Int?

    public init(
        isLoading: Bool = true,
        loadingProgress: Double? = nil,
        currentPage: Int? = nil,
        totalPages: Int? = nil,
        resourceStartPages: [String: Int] = [:],
        resourcePageCounts: [String: Int] = [:],
        currentChapterPage: Int? = nil,
        currentChapterTotalPages: Int? = nil
    ) {
        self.isLoading = isLoading
        self.loadingProgress = loadingProgress
        self.currentPage = currentPage
        self.totalPages = totalPages
        self.resourceStartPages = resourceStartPages
        self.resourcePageCounts = resourcePageCounts
        self.currentChapterPage = currentChapterPage
        self.currentChapterTotalPages = currentChapterTotalPages
    }

    /// Places a locator on a specific page, mirroring the website's `findExactPageForLocator`.
    ///
    /// Uses the resource's own start page plus the locator's progression *within* that resource,
    /// rather than the cruder `totalProgression * totalPages`, which drifts because chapters
    /// differ in length. Nil when the resource has not been measured yet; the resource's first
    /// page when its span is not known.
    public func page(for locator: Locator) -> Int? {
        let href = PageGeometry.key(for: locator.href)
        guard let start = resourceStartPages[href] else { return nil }
        guard let pages = resourcePageCounts[href], pages > 1 else { return start }

        let progression = min(max(locator.locations.progression ?? 0, 0), 1)
        return start + Int((progression * Double(pages - 1)).rounded())
    }
}

/// Turning Readium's visible-progression range into a page index and a page count.
///
/// This is the whole reason the port does not need Android's `PaginationListener`, which has no
/// Swift counterpart. The toolkit's injected script reports, for the resource on screen:
///
/// ```js
/// b = { first: scrollX / scrollWidth, last: (scrollX + innerWidth) / scrollWidth }
/// ```
///
/// and hands that range out publicly as `NavigatorViewport.Resource.progression`. So the width of
/// the range is `innerWidth / scrollWidth` -- the reciprocal of the page count -- and the offset
/// divided by the width is the page index. Those are the same two numbers Kotlin's
/// `onPageChanged(pageIndex:totalPages:)` carries, taken one division earlier.
///
/// **Paginated layout only.** In scrolled mode the same script measures `scrollY/scrollHeight`
/// against `innerHeight`, so the "pages" become screenfuls that move continuously rather than
/// snapping -- a number that changes while a finger is on the screen is not a page number. The
/// caller gates on the layout; this type only does the arithmetic.
public enum PageGeometry {

    /// How many pages the resource spans, or nil when the range cannot describe one.
    ///
    /// A zero-width range means the resource has not reported its geometry yet (the spread view
    /// returns `0 ... 0` for a resource that is not the one on screen), which is absence rather
    /// than a one-page chapter.
    public static func pageCount(in progression: ClosedRange<Double>) -> Int? {
        let width = progression.upperBound - progression.lowerBound
        guard width > 0 else { return nil }
        return max(1, Int((1 / width).rounded()))
    }

    /// The 0-based page within the resource.
    public static func pageIndex(in progression: ClosedRange<Double>) -> Int? {
        let width = progression.upperBound - progression.lowerBound
        guard width > 0 else { return nil }
        return max(0, Int((progression.lowerBound / width).rounded()))
    }

    /// The string every page-count lookup is keyed by: normalised, with any query and fragment
    /// removed.
    ///
    /// A live locator's href can carry a fragment the reading-order link never had, and
    /// `AnyURL ==` compares raw strings strictly -- it is deprecated here for exactly that
    /// reason -- so matching on the value would miss. Android learned this as a footer whose page
    /// number jumped backwards mid-chapter: its lookup loop had no early exit, so a failed match
    /// on the current resource left whichever earlier resource matched last as the answer.
    ///
    /// Both sides are stripped, unlike ``ChapterTitleIndex``, which keys on the full normalised
    /// URL and retries stripped. A page count is per *resource*, so a fragment can never be part
    /// of the identity and there is nothing for a two-step lookup to gain.
    public static func key(for href: AnyURL) -> String {
        href.normalized.removingQuery().removingFragment().string
    }

    public static func key(for link: Link) -> String {
        key(for: link.url())
    }
}

/// Keeps ``DynamicPageCount`` current as the reader moves.
///
/// Its only live input is the navigator's viewport, which is why there is no polling and no
/// JavaScript here: the per-resource page count and the page within it both fall out of the
/// visible progression range. What it cannot know on its own is the *other* resources' page
/// counts -- that is the sweep's job, delivered through ``apply(countsByHref:)``.
///
/// Not an actor and not `Sendable`: it is driven entirely from the navigator delegate, which is
/// `@MainActor`, and the arithmetic is cheap enough that moving it off would only add hops.
@MainActor
public final class DynamicPageCountTracker {

    public private(set) var state = DynamicPageCount()

    /// Reading order, as fragment-free key strings, in order.
    private let readingOrder: [String]

    private var pageCounts: [String: Int] = [:]
    /// Derived from ``pageCounts`` alone, so they are rebuilt when it changes rather than on
    /// every page turn.
    private var startPages: [String: Int] = [:]
    private var totalPages = 0

    private var currentHref: String?
    private var currentPageIndex = 0
    private var currentResourcePageCount: Int?
    private var loadingProgress: Double?

    public init(readingOrder links: [Link]) {
        readingOrder = links.map { PageGeometry.key(for: $0) }
    }

    /// Drops any applied counts and returns to the loading state. Call before re-sweeping for a
    /// new settings fingerprint, so the footer does not keep showing numbers measured under the
    /// settings the reader just changed away from.
    public func markLoading() {
        pageCounts = [:]
        startPages = [:]
        totalPages = 0
        loadingProgress = nil
        recompute()
    }

    /// How far the sweep has got. Ignored once counts have arrived, so a report that lands late
    /// cannot put a finished footer back into loading.
    public func reportProgress(completed: Int, total: Int) {
        guard total > 0, pageCounts.isEmpty else { return }
        loadingProgress = Double(completed) / Double(total)
        state.loadingProgress = loadingProgress
    }

    /// Applies real, swept per-resource counts, ending the loading state.
    ///
    /// A reading-order resource missing from the map falls back to one page rather than being
    /// dropped: every page after a hole would otherwise be numbered wrong, which is worse than
    /// one chapter being short by a page.
    public func apply(countsByHref counts: [String: Int]) {
        pageCounts = Dictionary(
            uniqueKeysWithValues: readingOrder.map { ($0, max(1, counts[$0] ?? 1)) }
        )

        var pagesBefore = 0
        var starts: [String: Int] = [:]
        starts.reserveCapacity(readingOrder.count)
        for href in readingOrder {
            starts[href] = pagesBefore + 1
            pagesBefore += pageCounts[href] ?? 1
        }
        startPages = starts
        totalPages = pagesBefore

        recompute()
    }

    /// The live input: which resource is on screen and where in it.
    ///
    /// Takes the first visible resource. A two-page spread can show two, and the page the reader
    /// is "on" is the one they read first -- which is also what keeps the number from jumping by
    /// two at a chapter boundary.
    public func viewportDidChange(_ viewport: NavigatorViewport?) {
        guard let resource = viewport?.resources.first else { return }

        currentHref = PageGeometry.key(for: resource.href)
        currentPageIndex = PageGeometry.pageIndex(in: resource.progression) ?? 0
        currentResourcePageCount = PageGeometry.pageCount(in: resource.progression)
        recompute()
    }

    /// What the sweep does not have to measure.
    ///
    /// The resource on screen reports its own page count through the viewport, for free and
    /// already settled. Handing that to the sweeper means the chapter the reader is actually in
    /// is never measured twice.
    public var measuredCurrentResource: (href: String, pages: Int)? {
        guard let currentHref, let currentResourcePageCount else { return nil }
        return (currentHref, currentResourcePageCount)
    }

    private func recompute() {
        guard !pageCounts.isEmpty else {
            state = DynamicPageCount(isLoading: true, loadingProgress: loadingProgress)
            return
        }

        let start = currentHref.flatMap { startPages[$0] }
        // The swept count is the one every other page number is derived from, so the footer uses
        // it here too rather than the live one -- otherwise the chapter total could disagree with
        // the book total by a page on exactly the chapter being read.
        let chapterPages = currentHref.flatMap { pageCounts[$0] }

        state = DynamicPageCount(
            isLoading: false,
            loadingProgress: nil,
            currentPage: start.map { $0 + currentPageIndex },
            totalPages: totalPages,
            resourceStartPages: startPages,
            resourcePageCounts: pageCounts,
            currentChapterPage: currentHref == nil ? nil : currentPageIndex + 1,
            currentChapterTotalPages: chapterPages
        )
    }
}
