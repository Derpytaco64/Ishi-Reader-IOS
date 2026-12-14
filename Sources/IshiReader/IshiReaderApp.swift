import SwiftUI

@main
struct IshiReaderApp: App {

    /// One graph for the process. Built here rather than per screen so there is exactly one
    /// database handle and one configured `APIClient`.
    private let environment = AppEnvironment.live()

    var body: some Scene {
        WindowGroup {
            RootView(environment: environment)
        }
        // The coordinator alone is captured, not the whole environment: this closure is
        // `@Sendable` and runs off the main actor, and `AppEnvironment` is a plain class that
        // holds things which are not safe to carry across that line. The coordinator is an actor.
        .backgroundTask(.appRefresh(BackgroundSync.identifier)) {
            [sync = environment.sync, prefetcher = environment.prefetcher] in
            await BackgroundSync.run(coordinator: sync, prefetcher: prefetcher)
        }
    }
}
