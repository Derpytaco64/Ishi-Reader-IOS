import SwiftUI

/// Decides whether the app shows the login flow or the signed-in app.
///
/// Deliberately the *only* place that decision is made. Scattering it would mean several screens
/// each deciding what "signed in" means, and on this server "signed in" is already subtle: a
/// stale cached session counts, and a 401 from a reachable server does not.
public struct RootView: View {

    private let environment: AppEnvironment

    @State private var loginModel: LoginViewModel
    @State private var isSignedIn = false
    /// Held for the life of the app so the network monitor it owns keeps running.
    @State private var reachability: NetworkReachability?
    @Environment(\.scenePhase) private var scenePhase
    /// Bumped on every sign-in. `MainTabsScreen` builds its view models once, in an initialiser
    /// SwiftUI is free to skip on a re-render, so identity is what actually forces a new set.
    @State private var sessionID = 0

    public init(environment: AppEnvironment) {
        self.environment = environment
        self._loginModel = State(
            initialValue: LoginViewModel(
                preferences: environment.preferences,
                api: environment.api,
                auth: environment.auth
            )
        )
    }

    public var body: some View {
        Group {
            if isSignedIn {
                MainTabsScreen(environment: environment) {
                    Task {
                        await environment.auth.logout()
                        environment.preferences.clearSession()
                        isSignedIn = false
                    }
                }
                // A fresh shell per session, so signing out and back in as a different user
                // cannot leave the previous one's library, shelves or settings on screen.
                .id(sessionID)
            } else {
                LoginScreen(model: loginModel) { _ in
                    sessionID += 1
                    isSignedIn = true
                    // Straight after a sign-in, because the commonest way to accumulate an
                    // outbox is to use the app with no server to reach and then sign in once
                    // there is one.
                    environment.sync.syncInBackground()
                }
            }
        }
        // The three triggers that actually carry the offline story, with the background task as
        // the fourth and least reliable -- see `BackgroundSync` for why that ordering is forced
        // on iOS rather than chosen.
        .task { startWatchingTheNetwork() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                environment.sync.syncInBackground()
            case .background:
                // Asked for on the way out rather than at launch: a request submitted while the
                // app is on screen is one iOS has to hold for the whole session, and the drain
                // that matters has already run by then anyway.
                BackgroundSync.schedule()
            default:
                break
            }
        }
    }

    private func startWatchingTheNetwork() {
        guard reachability == nil else { return }
        let monitor = NetworkReachability { [sync = environment.sync] in
            sync.syncInBackground()
        }
        monitor.start()
        reachability = monitor
    }
}

#if DEBUG
#Preview("Server") {
    LoginScreen(model: .preview(stage: .server)) { _ in }
}

#Preview("Picker") {
    LoginScreen(
        model: .preview(stage: .pick, users: LoginViewModel.previewUsers)
    ) { _ in }
}

#Preview("Password") {
    LoginScreen(
        model: .preview(
            stage: .password,
            selectedUser: LoginViewModel.previewUsers.first,
            error: "Invalid username or password"
        )
    ) { _ in }
}
#endif
