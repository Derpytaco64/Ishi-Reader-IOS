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
        if isSignedIn {
            MainTabsScreen(environment: environment) {
                Task {
                    await environment.auth.logout()
                    environment.preferences.clearSession()
                    isSignedIn = false
                }
            }
            // A fresh shell per session, so signing out and back in as a different user cannot
            // leave the previous one's library, shelves or settings on screen.
            .id(sessionID)
        } else {
            LoginScreen(model: loginModel) { _ in
                sessionID += 1
                isSignedIn = true
            }
        }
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
