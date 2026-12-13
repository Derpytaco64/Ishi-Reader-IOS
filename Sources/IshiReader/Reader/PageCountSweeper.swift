import Foundation
import ReadiumShared

/// Measures one resource's real page count.
///
/// Split out from ``PageCountSweeper`` so the sweep's own logic -- slicing, resuming,
/// checkpointing, the fallback for a resource that will not settle -- can be tested without a
/// window, a web view or a run loop, none of which this project has access to. The real
/// implementation drives a hidden navigator; see `NavigatorResourceMeasurer`.
///
/// Returns nil when the resource could not be measured in time. The sweeper decides what that
/// means, so a measurer never has to invent a number.
@MainActor
public protocol ResourceMeasuring: AnyObject {
    func measure(_ link: Link) async -> Int?
}

/// Measures every resource in a book, so the page count is a fact rather than an extrapolation.
///
/// Ports `PageCountSweeper.kt`. The expensive part is unavoidable on either platform -- a long
/// book is hundreds of real renders, and that is minutes of work however it is arranged -- so
/// what matters is that none of it is ever wasted:
///
/// - **Nothing is measured twice.** ``sweep(measurers:previouslyMeasured:...)`` seeds from an
///   interrupted sweep's checkpoint, so leaving the book and coming back resumes rather than
///   starting the book over. On the 555-resource novel the Android build was tuned against, a
///   reader who never sits still for the whole sweep would otherwise never get a page count.
/// - **Work survives interruption.** A checkpoint every ``checkpointInterval`` resources, and one
///   more when the sweep ends for *any* reason, cancellation included. Without that last flush an
///   interrupted sweep throws away up to twenty resources of real render work.
/// - **Several at once.** The reading order is split into one contiguous slice per measurer.
///   Contiguous rather than interleaved on purpose: a navigator preloads its neighbours, so a
///   worker walking forward through adjacent resources often finds the next one already loaded.
///
/// **Not an estimator.** A resource that will not settle counts as one page rather than being
/// guessed at from its neighbours, and that is deliberate: see ``DynamicPageCount`` for what
/// estimating did to the Android build's totals.
@MainActor
public final class PageCountSweeper {

    /// How often partial results are handed back. Small enough that an interruption costs
    /// seconds rather than minutes; large enough that a sweep is not dominated by its own
    /// bookkeeping.
    public static let checkpointInterval = 20

    /// The most measurers a caller should ever run at once.
    ///
    /// Each one is a navigator, and each navigator holds its own web views plus the neighbours it
    /// preloads. The limit is memory on the oldest device this app supports, not throughput --
    /// and throughput saturates well before it anyway, because every web view on the system
    /// shares one rendering process per origin and a measurement is mostly waiting.
    public static let maxMeasurers = 4

    private let readingOrder: [Link]

    public init(readingOrder: [Link]) {
        self.readingOrder = readingOrder
    }

    /// Runs the sweep and returns a page count for every resource in the reading order.
    ///
    /// - Parameters:
    ///   - measurers: One per concurrent worker. The reading order is split between them.
    ///   - previouslyMeasured: A checkpoint to resume from. Entries not in this book's reading
    ///     order, and non-positive counts, are discarded -- a cached partial can outlive the file
    ///     it was measured from, since a re-downloaded book keeps its manifest URL.
    ///   - awaitIdle: Awaited before each resource, so a caller can hold the sweep off while the
    ///     reader is actually using the book. Measuring is real render work competing with the
    ///     foreground navigator, which the reader feels as page-turn jank for the sweep's whole
    ///     duration. Gated per resource rather than by cancelling and restarting, which would
    ///     throw away everything measured so far.
    ///   - onProgress: After each resource, with the count known so far and the total.
    ///   - onCheckpoint: Every ``checkpointInterval`` resources, and once more when the sweep
    ///     ends however it ends.
    public func sweep(
        measurers: [any ResourceMeasuring],
        previouslyMeasured: [String: Int] = [:],
        awaitIdle: @escaping @MainActor () async -> Void = {},
        onProgress: @escaping @MainActor (Int, Int) -> Void = { _, _ in },
        onCheckpoint: @escaping @MainActor ([String: Int]) async -> Void = { _ in }
    ) async -> [String: Int] {
        guard !readingOrder.isEmpty else { return [:] }
        let total = readingOrder.count

        var results: [String: Int] = [:]
        results.reserveCapacity(total)
        for link in readingOrder {
            let href = PageGeometry.key(for: link)
            if let pages = previouslyMeasured[href], pages > 0 {
                results[href] = pages
            }
        }
        onProgress(results.count, total)

        let remaining = readingOrder.filter { results[PageGeometry.key(for: $0)] == nil }
        guard !remaining.isEmpty else { return results }

        let state = SweepState(
            results: results,
            total: total,
            onProgress: onProgress,
            onCheckpoint: onCheckpoint
        )

        let workers = min(measurers.count, remaining.count)
        guard workers > 0 else { return results }

        let slices = Self.slices(of: remaining, into: workers)

        await withTaskGroup(of: Void.self) { group in
            for (index, slice) in slices.enumerated() {
                let measurer = measurers[index]
                group.addTask { @MainActor in
                    for link in slice {
                        if Task.isCancelled { return }
                        await awaitIdle()
                        if Task.isCancelled { return }

                        // A resource that could not be measured counts as one page. Dropping it
                        // instead would shift every page after it, which is worse: one short
                        // chapter beats the rest of the book being misnumbered.
                        let pages = await measurer.measure(link) ?? 1
                        await state.record(PageGeometry.key(for: link), pages: max(1, pages))
                    }
                }
            }
        }

        // The final flush, and the reason the workers check for cancellation rather than letting
        // it propagate: cancellation here is the *expected* path, not an error -- it is what
        // leaving the book mid-sweep looks like -- and without this, everything measured since
        // the last checkpoint is thrown away. Up to twenty resources of real render work, on a
        // book where the whole sweep is minutes long.
        //
        // Inline rather than detached, so a caller that awaits the sweep knows the write has
        // landed. Swift's cancellation is cooperative: awaiting a non-throwing async call in a
        // cancelled task still runs it, so this executes on the cancelled path too.
        await onCheckpoint(state.results)

        return state.results
    }

    /// Contiguous slices, as evenly sized as they divide.
    static func slices<T>(of items: [T], into count: Int) -> [[T]] {
        guard count > 1 else { return items.isEmpty ? [] : [items] }

        let size = (items.count + count - 1) / count
        return stride(from: 0, to: items.count, by: size).map {
            Array(items[$0 ..< min($0 + size, items.count)])
        }
    }
}

/// The sweep's shared tally.
///
/// A class on the main actor rather than an actor of its own: every worker is already
/// `@MainActor` (a navigator cannot be driven from anywhere else), so this is confined by
/// construction and an actor hop per resource would buy nothing.
@MainActor
private final class SweepState {

    private(set) var results: [String: Int]
    private let total: Int
    private let onProgress: @MainActor (Int, Int) -> Void
    private let onCheckpoint: @MainActor ([String: Int]) async -> Void
    private var sinceCheckpoint = 0

    init(
        results: [String: Int],
        total: Int,
        onProgress: @escaping @MainActor (Int, Int) -> Void,
        onCheckpoint: @escaping @MainActor ([String: Int]) async -> Void
    ) {
        self.results = results
        self.total = total
        self.onProgress = onProgress
        self.onCheckpoint = onCheckpoint
    }

    func record(_ href: String, pages: Int) async {
        if results.updateValue(pages, forKey: href) == nil {
            onProgress(results.count, total)
        }

        sinceCheckpoint += 1
        guard sinceCheckpoint >= PageCountSweeper.checkpointInterval else { return }
        sinceCheckpoint = 0
        // Snapshot before suspending, so a worker recording while the write is in flight cannot
        // mutate the dictionary being serialised.
        let snapshot = results
        await onCheckpoint(snapshot)
    }
}
