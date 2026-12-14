import Foundation

/// One queue of writes the server has not confirmed yet, and the two things a drain needs to know
/// about it: whether it holds anything, and how to push what it holds.
///
/// Android has a `*SyncWorker` class per outbox, each a `CoroutineWorker` WorkManager instantiates
/// by reflection through `IshiWorkerFactory`. There is nothing to instantiate here -- the
/// repository that owns the queue is already long-lived -- so the worker collapses into a
/// conformance on the repository itself, and `SyncCoordinator` is the one thing that decides when
/// any of them run.
///
/// Phases 6 and 8 bring their own queues (reading time, listening time, AniList); their tables
/// are already in the v1 schema. Each adds a conformance here and a line in `AppEnvironment`
/// rather than a second coordinator.
public protocol OutboxDrain: Sendable {

    /// For the log, and so a failing drain can be named rather than counted.
    var name: String { get }

    /// Whether this queue is holding anything. Lets a pass that would do nothing cost three
    /// counts rather than three round trips -- and, more visibly, keeps the sync indicator from
    /// blinking on every foreground entry of an app with nothing to push.
    func hasPendingWork() async -> Bool

    /// Pushes what is queued. Returns whether the queue is now empty.
    ///
    /// **False is "try again later", never an error to show anyone.** Everything these drains
    /// push was already written locally and is already on screen; a failure means the network
    /// was not there, which the person holding the phone already knows.
    func drain() async -> Bool
}

// MARK: - The queues that exist today

extension PositionRepository: OutboxDrain {

    public nonisolated var name: String { "positions" }

    public func hasPendingWork() async -> Bool {
        await hasPendingPositions()
    }

    public func drain() async -> Bool {
        await flushPending()
    }
}

extension LibraryPrefsRepository: OutboxDrain {

    public nonisolated var name: String { "library prefs" }

    public func hasPendingWork() async -> Bool {
        await hasPendingPatch()
    }

    public func drain() async -> Bool {
        await flushPendingPatch()
    }
}

extension AnnotationsRepository: OutboxDrain {

    public nonisolated var name: String { "annotations" }

    public func hasPendingWork() async -> Bool {
        await hasPendingWrites()
    }

    public func drain() async -> Bool {
        await flushOutbox()
    }
}
