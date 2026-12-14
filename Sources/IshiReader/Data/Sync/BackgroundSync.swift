import BackgroundTasks
import Foundation

/// The opportunistic half of the drain: a background app refresh that pushes whatever is queued
/// while the app is not on screen.
///
/// **This is the bonus, not the mechanism.** Android's WorkManager job is a promise the OS keeps:
/// a `NetworkType.CONNECTED` constraint means the work runs when connectivity returns, app alive
/// or not. `BGTaskScheduler` promises nothing of the kind -- iOS decides when, or whether, based
/// on how often the app is used and a budget nobody can inspect -- and the ways this particular
/// app is installed make it worse: a SideStore signature expires every week, and an app that
/// cannot launch does not get background time either. So the real triggers are foreground entry,
/// sign-in and network restore (see `SyncTriggers`), and this is what catches the case where the
/// phone has been in a pocket all morning with a queued highlight in it.
///
/// Registered through SwiftUI's `.backgroundTask(.appRefresh:)` rather than
/// `BGTaskScheduler.register`, which has to be called before the app finishes launching and would
/// mean an `AppDelegate` whose only job is to exist.
public enum BackgroundSync {

    /// Must match an entry in `BGTaskSchedulerPermittedIdentifiers` (see `project.yml`), or the
    /// submission below throws and the whole thing silently never runs. `AppInfoTests` checks the
    /// two agree, because nothing else can.
    public static let identifier = "com.ishireader.app.refresh"

    /// The soonest iOS is asked to consider running it. A floor, not a schedule: the system
    /// routinely waits far longer, and the app has usually drained everything on foreground entry
    /// long before this fires.
    public static let earliestDelay: TimeInterval = 15 * 60

    /// What the background task does: push what is queued, then pull what a downloaded book will
    /// need if the network is gone by the time it is opened. Asks for another slot if anything is
    /// still queued -- there is no retry policy to configure here the way WorkManager has one, so
    /// re-submitting is the retry.
    ///
    /// Pushing first, deliberately. The two are independent, but a background task can be stopped
    /// at any moment, and what this device holds and the server has never seen is worth more than
    /// a cache that can be filled again later.
    public static func run(coordinator: SyncCoordinator, prefetcher: LibraryMetadataPrefetcher?) async {
        let settled = await coordinator.sync()
        await prefetcher?.prefetchAllDownloaded()
        if !settled { schedule() }
    }

    /// Asks for a slot. Called when the app goes to the background, and again by `run` when a
    /// pass leaves something behind.
    public static func schedule(now: Date = Date()) {
        do {
            try BGTaskScheduler.shared.submit(request(now: now))
        } catch {
            // Expected on a Simulator, and whenever the system decides the app has asked too
            // often. Neither is worth surfacing: every trigger that actually matters is in the
            // foreground.
            Log.sync.debug(
                "background refresh was not accepted: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    static func request(now: Date = Date()) -> BGAppRefreshTaskRequest {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = now.addingTimeInterval(earliestDelay)
        return request
    }
}
