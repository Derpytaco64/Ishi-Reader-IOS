import Foundation

/// Decides when the outboxes are drained, and is the only thing that does.
///
/// Android gets this from WorkManager: each queue has a `*SyncWorker`, `SyncScheduler` enqueues
/// them as unique work with `ExistingWorkPolicy.KEEP`, and the OS runs them when a network
/// constraint is met -- including when the app is not running at all. iOS has no equivalent worth
/// relying on. `BGTaskScheduler` is opportunistic at the best of times and markedly worse for a
/// sideloaded app whose signature expires every week, so **foreground entry and sign-in are the
/// primary triggers here and the background task is a bonus**, which is the inversion this plan's
/// "WorkManager → iOS caveat" calls for.
///
/// An `actor` rather than an `@Observable` on the main actor: it is built in `AppEnvironment`,
/// which is not main-actor-isolated, and the one thing a screen wants from it -- whether a sync is
/// happening -- is published through `activity()` instead. That keeps the sync layer free of any
/// view's isolation, which matters because a `BGTaskScheduler` handler is not on the main actor
/// either.
public actor SyncCoordinator {

    private let api: APIClient
    private let drains: [any OutboxDrain]

    /// The pass executing right now, if any.
    private var running: Task<Bool, Never>?
    /// The pass promised to everyone who asked while `running` was busy. There is at most one,
    /// and everyone who asks during a pass shares it.
    private var queued: Task<Bool, Never>?

    private var observers: [UUID: AsyncStream<Bool>.Continuation] = [:]

    /// Whether a pass is actually pushing something. Deliberately false for a pass that finds
    /// nothing queued, which is most of them -- Android's ring watches `WorkInfo.State.RUNNING`
    /// for the same reason, since a spinner that turns on every time the app is opened says
    /// nothing about whether anything is being synced.
    public private(set) var isSyncing = false

    public init(api: APIClient, drains: [any OutboxDrain]) {
        self.api = api
        self.drains = drains
    }

    // MARK: - Running one

    /// Drains every queue, and returns whether they all came back empty.
    ///
    /// **A caller is always given a pass that starts after its own call.** That is the one
    /// property worth the bookkeeping below: `sync()` is called right after a local write as well
    /// as on foreground entry, so a caller joining the pass already in flight could be joining one
    /// that read the outbox before its row existed and would report "settled" about work it never
    /// saw. Callers that arrive mid-pass therefore share one *follow-up* pass rather than the
    /// running one -- coalesced like Android's `ExistingWorkPolicy.KEEP`, but with the extra
    /// promise that the queue is read again afterwards.
    @discardableResult
    public func sync() async -> Bool {
        if let queued { return await queued.value }

        if let running {
            let task = Task { [weak self] in
                _ = await running.value
                guard let self else { return false }
                return await self.runQueued()
            }
            queued = task
            return await task.value
        }

        return await run()
    }

    /// Fire-and-forget, for the places that want a drain started but have nothing to do with the
    /// answer: a scene coming to the foreground, a screen that has just saved something.
    public nonisolated func syncInBackground() {
        Task { await self.sync() }
    }

    /// Whether anything at all is waiting to be pushed.
    public func hasPendingWork() async -> Bool {
        for drain in drains {
            if await drain.hasPendingWork() { return true }
        }
        return false
    }

    private func runQueued() async -> Bool {
        queued = nil
        return await run()
    }

    private func run() async -> Bool {
        // `running` is cleared by the task itself rather than here, so it is already nil by the
        // time anyone awaiting that task resumes. Clearing it after `await task.value` instead
        // would leave a window in which the finished pass still looks like it is running, and the
        // queued pass -- which resumes in exactly that window -- would have to spin waiting for a
        // flag the caller it is racing had not got round to clearing yet.
        let task = Task { [weak self] in
            guard let self else { return false }
            let result = await self.pass()
            await self.finished()
            return result
        }
        running = task
        return await task.value
    }

    private func finished() {
        running = nil
    }

    private func pass() async -> Bool {
        // Not configured means no server URL has been entered yet, or the process was woken for
        // the background task before anything restored one. Nothing can be pushed, and reporting
        // "settled" would tell a `BGTask` handler it had finished work it never started.
        guard await api.isConfigured else { return false }
        guard await hasPendingWork() else { return true }

        setSyncing(true)
        defer { setSyncing(false) }

        var settled = true
        for drain in drains {
            guard await drain.hasPendingWork() else { continue }
            if await drain.drain() == false {
                settled = false
                Log.sync.debug("\(drain.name, privacy: .public) is still holding writes")
            }
        }
        return settled
    }

    // MARK: - Watching

    /// Emits whenever a sync starts or stops, beginning with the current state.
    ///
    /// A stream rather than an `@Observable` property: this actor is not on the main actor and a
    /// SwiftUI view cannot observe it directly. The view holds one `for await` in a `.task`,
    /// which also means the subscription ends with the view rather than needing to be cancelled.
    public func activity() -> AsyncStream<Bool> {
        // Unbounded on purpose: a `.bufferingNewest(1)` stream can collapse a start and the stop
        // that follows it into one value, which is exactly the pair a watcher cares about.
        let (stream, continuation) = AsyncStream<Bool>.makeStream(of: Bool.self)
        let id = UUID()
        observers[id] = continuation
        continuation.yield(isSyncing)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopWatching(id) }
        }
        return stream
    }

    private func stopWatching(_ id: UUID) {
        observers[id] = nil
    }

    private func setSyncing(_ value: Bool) {
        guard value != isSyncing else { return }
        isSyncing = value
        for continuation in observers.values { continuation.yield(value) }
    }
}
