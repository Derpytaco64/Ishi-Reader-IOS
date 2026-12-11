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
    }
}
