import Foundation

public struct TimeLimitExceeded: Error, Sendable {
    public let seconds: Double
    public init(seconds: Double) { self.seconds = seconds }
}

/// Runs `operation`, giving up after `seconds`.
///
/// Ports Kotlin's `withTimeoutOrNull`, which has no Swift equivalent. The reason it is needed at
/// all: `APIClient`'s session allows 30 seconds per request, which is right for a single
/// user-initiated call and badly wrong for the position check Home runs once per previously-read
/// book. A server that accepts connections but answers slowly would hold the Home refresh for
/// half a minute per book; a short box turns that into "show what we have".
///
/// The losing child task is cancelled, and `URLSession`'s Swift concurrency bridge honours
/// cancellation, so a timed-out request is actually torn down rather than left running.
public func withTimeLimit<T: Sendable>(
    seconds: Double,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TimeLimitExceeded(seconds: seconds)
        }
        defer { group.cancelAll() }
        // Exactly two tasks were added, so there is always a first result to take.
        return try await group.next()!
    }
}

/// Runs `operation` for each element, at most `limit` at a time, and returns the results in input
/// order.
///
/// Android fans these out with an unbounded `map { async { ... } }.awaitAll()`. That is fine on a
/// handful of books and not fine on a long reading history: every task would be started at once,
/// `URLSession` would queue all but a few of them behind its per-host connection limit, and the
/// per-request time box above would then expire on requests that had not been sent yet -- turning
/// a slow refresh into a wrong one. Bounding the fan-out keeps every timeout measuring the thing
/// it is supposed to measure.
public func mapConcurrently<Element: Sendable, Output: Sendable>(
    _ elements: [Element],
    limit: Int,
    _ transform: @escaping @Sendable (Element) async -> Output
) async -> [Output] {
    guard !elements.isEmpty else { return [] }
    let bound = max(1, limit)

    return await withTaskGroup(of: IndexedOutput<Output>.self) { group in
        var results = [Output?](repeating: nil, count: elements.count)
        var next = 0

        while next < min(bound, elements.count) {
            let index = next
            let element = elements[index]
            group.addTask { IndexedOutput(index: index, output: await transform(element)) }
            next += 1
        }

        while let finished = await group.next() {
            results[finished.index] = finished.output
            if next < elements.count {
                let index = next
                let element = elements[index]
                group.addTask { IndexedOutput(index: index, output: await transform(element)) }
                next += 1
            }
        }

        // Every index was filled: the loop above only exits once each task has reported.
        return results.map { $0! }
    }
}

/// A result paired with where it belongs in the output. A named type rather than a tuple because
/// it crosses a task group, where `Sendable` has to be spelled out.
private struct IndexedOutput<Output: Sendable>: Sendable {
    let index: Int
    let output: Output
}
