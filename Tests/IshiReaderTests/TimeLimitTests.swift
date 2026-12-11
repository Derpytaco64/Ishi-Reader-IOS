import XCTest
@testable import IshiReader

/// The two concurrency primitives the port needs and Swift does not supply: a timeout, and a
/// bounded fan-out. Both exist because of something Home does once per previously-read book, so
/// getting them wrong is a slow or wrong home screen rather than a crash.
final class TimeLimitTests: XCTestCase {

    // MARK: - withTimeLimit

    func testAnOperationThatFinishesInTimeReturnsItsValue() async throws {
        let value = try await withTimeLimit(seconds: 5) { 42 }
        XCTAssertEqual(value, 42)
    }

    func testAnOperationThatOverrunsThrows() async {
        do {
            _ = try await withTimeLimit(seconds: 0.1) {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return 1
            }
            XCTFail("a sleep twenty times longer than the limit must not be allowed to finish")
        } catch is TimeLimitExceeded {
            // expected
        } catch is CancellationError {
            // Also acceptable: the sleep observes the group's cancellation before the timeout
            // task's own error propagates. Either way the caller is not left waiting.
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    /// A timed-out call has to actually be torn down, not merely abandoned. If the loser kept
    /// running, a Home refresh over a slow connection would leave a growing pile of in-flight
    /// requests behind it.
    func testTheLosingOperationIsCancelled() async {
        let observed = CancellationProbe()

        _ = try? await withTimeLimit(seconds: 0.1) {
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                await observed.record()
            }
            return 0
        }

        // The group returns as soon as the timeout fires, so give the cancelled child a moment to
        // unwind before asking.
        try? await Task.sleep(nanoseconds: 300_000_000)
        let wasCancelled = await observed.cancelled
        XCTAssertTrue(wasCancelled)
    }

    func testAnOperationsOwnErrorIsNotSwallowedByTheTimeout() async {
        struct Boom: Error {}
        do {
            _ = try await withTimeLimit(seconds: 5) { () -> Int in throw Boom() }
            XCTFail("the operation's error has to reach the caller")
        } catch is Boom {
            // expected
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    // MARK: - mapConcurrently

    /// Results come back in input order regardless of which task finished first, because the
    /// caller is pairing them back up with the books they came from.
    func testResultsAreInInputOrderNotCompletionOrder() async {
        let delays = [40, 5, 30, 1, 20]
        let results = await mapConcurrently(delays, limit: 3) { delay -> Int in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
            return delay
        }
        XCTAssertEqual(results, delays)
    }

    func testAnEmptyInputDoesNoWork() async {
        let results = await mapConcurrently([Int](), limit: 4) { _ -> Int in
            XCTFail("nothing should run")
            return 0
        }
        XCTAssertTrue(results.isEmpty)
    }

    /// The whole point: no more than `limit` run at once. Unbounded fan-out is what the Android
    /// version does, and on iOS it would queue most requests behind `URLSession`'s per-host
    /// connection limit while the per-request timeout ran down on calls that had not been sent.
    func testNoMoreThanTheLimitRunAtOnce() async {
        let counter = ConcurrencyCounter()
        _ = await mapConcurrently(Array(0..<20), limit: 3) { _ -> Int in
            await counter.enter()
            try? await Task.sleep(nanoseconds: 2_000_000)
            await counter.leave()
            return 0
        }
        let peak = await counter.peak
        XCTAssertLessThanOrEqual(peak, 3)
        XCTAssertGreaterThan(peak, 1, "and it does run concurrently, or there was no point")
    }

    func testEveryElementIsTransformedExactlyOnce() async {
        let results = await mapConcurrently(Array(1...50), limit: 7) { $0 * 2 }
        XCTAssertEqual(results, (1...50).map { $0 * 2 })
    }

    /// A limit below one would otherwise start no tasks at all and hang on `group.next()`.
    func testANonsensicalLimitStillCompletes() async {
        let results = await mapConcurrently([1, 2, 3], limit: 0) { $0 }
        XCTAssertEqual(results, [1, 2, 3])
    }
}

private actor CancellationProbe {
    private(set) var cancelled = false
    func record() { cancelled = true }
}

private actor ConcurrencyCounter {
    private var current = 0
    private(set) var peak = 0

    func enter() {
        current += 1
        peak = max(peak, current)
    }

    func leave() { current -= 1 }
}
