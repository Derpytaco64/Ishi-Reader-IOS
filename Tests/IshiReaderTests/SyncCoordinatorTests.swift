import XCTest
@testable import IshiReader

/// The thing that decides when an outbox is drained.
///
/// Everything here is about *scheduling*, not about pushing: the drains are fakes, and what is
/// being pinned down is that two passes never overlap, that a caller is never told "settled"
/// about a pass that could not have seen its write, and that a pass with nothing to do stays
/// invisible. The pushing itself belongs to each repository's own tests.
final class SyncCoordinatorTests: XCTestCase {

    // MARK: - Doubles

    /// Holds a pass open at a known point until a test lets it through.
    private actor Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var arrivals: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        private var arrived = 0

        func wait() async {
            arrived += 1
            for continuation in arrivals { continuation.resume() }
            arrivals = []
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        /// Lets a test wait for a pass to *reach* the gate rather than sleeping and hoping.
        func waitForArrival() async {
            guard arrived == 0 else { return }
            await withCheckedContinuation { arrivals.append($0) }
        }

        func open() {
            isOpen = true
            for continuation in waiters { continuation.resume() }
            waiters = []
        }
    }

    /// A queue that counts how many times it was asked to push. One `drain()` pushes one item,
    /// which is what makes "did the caller's own pass see the write it made" observable.
    private actor FakeDrain: OutboxDrain {
        nonisolated let name: String

        private var queued: Int
        private let settles: Bool
        private let gate: Gate?
        private var passes = 0

        init(name: String = "fake", queued: Int = 1, settles: Bool = true, gate: Gate? = nil) {
            self.name = name
            self.queued = queued
            self.settles = settles
            self.gate = gate
        }

        func hasPendingWork() async -> Bool { queued > 0 }

        func drain() async -> Bool {
            passes += 1
            if let gate { await gate.wait() }
            if settles { queued = max(0, queued - 1) }
            return queued == 0
        }

        func queueOneMore() { queued += 1 }
        func passCount() -> Int { passes }
    }

    private func coordinator(_ drains: [any OutboxDrain]) async throws -> SyncCoordinator {
        SyncCoordinator(api: try await makeStubbedAPIClient(), drains: drains)
    }

    private func assertPasses(
        _ drain: FakeDrain,
        _ expected: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let actual = await drain.passCount()
        XCTAssertEqual(actual, expected, drain.name, file: file, line: line)
    }

    // MARK: - One pass

    func testEveryQueueWithSomethingInItIsDrained() async throws {
        let positions = FakeDrain(name: "positions")
        let annotations = FakeDrain(name: "annotations")
        let coordinator = try await coordinator([positions, annotations])

        let settled = await coordinator.sync()

        XCTAssertTrue(settled)
        await assertPasses(positions, 1)
        await assertPasses(annotations, 1)
    }

    /// A queue with nothing in it is not asked to push. Three counts beat three round trips, and
    /// on a phone that has been offline all week it is the difference between a foreground entry
    /// costing nothing and costing a timeout per queue.
    func testAnEmptyQueueIsNotPushed() async throws {
        let empty = FakeDrain(queued: 0)
        let coordinator = try await coordinator([empty])

        let settled = await coordinator.sync()

        XCTAssertTrue(settled)
        await assertPasses(empty, 0)
    }

    /// Failure is per queue: an annotation that will not go through must not keep a reading
    /// position from being pushed in the same pass.
    func testOneQueueFailingDoesNotStopTheRest() async throws {
        let stuck = FakeDrain(name: "stuck", settles: false)
        let fine = FakeDrain(name: "fine")
        let coordinator = try await coordinator([stuck, fine])

        let settled = await coordinator.sync()

        XCTAssertFalse(settled, "a queue still holding writes leaves the pass unsettled")
        await assertPasses(stuck, 1)
        await assertPasses(fine, 1)
    }

    /// Nothing can be pushed before a server URL exists, and saying "settled" would tell a
    /// background task it had finished work it never started.
    func testAnUnconfiguredClientIsNotSettled() async {
        let drain = FakeDrain()
        let coordinator = SyncCoordinator(api: APIClient(), drains: [drain])

        let settled = await coordinator.sync()

        XCTAssertFalse(settled)
        await assertPasses(drain, 0)
    }

    // MARK: - Overlap

    /// The property the bookkeeping exists for: everyone who asks during a pass shares one pass
    /// *after* it, so three callers mean two passes -- not four, and not one.
    func testCallersDuringAPassShareASingleFollowUp() async throws {
        let gate = Gate()
        let drain = FakeDrain(queued: 1, settles: false, gate: gate)
        let coordinator = try await coordinator([drain])

        let first = Task { await coordinator.sync() }
        await gate.waitForArrival()

        async let second = coordinator.sync()
        async let third = coordinator.sync()
        async let fourth = coordinator.sync()
        // The three have been started but not necessarily *run*; they have to reach `sync()`
        // while the first pass is still held at the gate, or they would each be a fresh pass and
        // the count below would be meaningless. There is nothing in the coordinator's surface to
        // wait on for that -- a caller that has joined the follow-up is indistinguishable from
        // one that has not started -- so this is the one place a sleep earns its keep.
        try await Task.sleep(nanoseconds: 100_000_000)
        await gate.open()

        _ = await first.value
        _ = await (second, third, fourth)

        await assertPasses(drain, 2)
    }

    /// And why it is a follow-up rather than the pass already running: a write made during a pass
    /// has to be pushed by the pass its writer is waiting on, not left for whatever comes next.
    func testAWriteMadeDuringAPassIsPushedByTheCallersOwnPass() async throws {
        let gate = Gate()
        let drain = FakeDrain(queued: 1, gate: gate)
        let coordinator = try await coordinator([drain])

        let first = Task { await coordinator.sync() }
        await gate.waitForArrival()

        // The order every local write takes: store it, then ask for a sync.
        await drain.queueOneMore()
        async let second = coordinator.sync()
        try await Task.sleep(nanoseconds: 100_000_000)
        await gate.open()

        _ = await first.value
        let settled = await second

        XCTAssertTrue(settled, "the caller's own pass ran after its write, so it saw it")
        await assertPasses(drain, 2)
    }

    // MARK: - What a watcher sees

    /// The stream is created before the sync and buffers from that moment, so this needs no
    /// waiting: by the time `sync()` returns, whatever it had to say has been yielded.
    func testAPassWithWorkReportsAStartAndAStop() async throws {
        let coordinator = try await coordinator([FakeDrain()])
        let activity = await coordinator.activity()

        await coordinator.sync()

        let reported = await firstValues(3, of: activity)
        XCTAssertEqual(reported, [false, true, false])
    }

    /// A foreground entry with an empty outbox is the common case, and a ring that spins every
    /// time the app is opened says nothing about whether anything is being synced. Asserted by
    /// running a real pass afterwards: if the empty one had reported anything, it would be these
    /// three values' prefix.
    func testAPassWithNothingToDoIsInvisible() async throws {
        let drain = FakeDrain(queued: 0)
        let coordinator = try await coordinator([drain])
        let activity = await coordinator.activity()

        await coordinator.sync()
        await drain.queueOneMore()
        await coordinator.sync()

        let reported = await firstValues(3, of: activity)
        XCTAssertEqual(reported, [false, true, false], "the empty pass should have reported nothing")
    }

    private func firstValues(_ count: Int, of stream: AsyncStream<Bool>) async -> [Bool] {
        var values: [Bool] = []
        for await value in stream {
            values.append(value)
            if values.count == count { break }
        }
        return values
    }
}
