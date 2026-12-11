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
    @State private var enteredOffline = false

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
            SignedInScaffold(environment: environment, enteredOffline: enteredOffline) {
                Task {
                    await environment.auth.logout()
                    environment.preferences.clearSession()
                    isSignedIn = false
                }
            }
        } else {
            LoginScreen(model: loginModel) { offline in
                enteredOffline = offline
                isSignedIn = true
            }
        }
    }
}

/// What a signed-in session looks like until the tab shell lands.
///
/// Not a placeholder in the Phase 0 sense: it talks to the real library endpoint through the real
/// repository, so the screenshot and an on-device install both confirm the whole stack -- cookie,
/// base URL, decode, cache -- actually works end to end before any of it is built on.
struct SignedInScaffold: View {

    let environment: AppEnvironment
    let enteredOffline: Bool
    let onSignOut: () -> Void

    @State private var books: [Book] = []
    @State private var isStale = false
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var user: PublicUser?

    var body: some View {
        SignedInContent(
            state: isLoading
                ? .loading
                : errorMessage.map { .failed($0) } ?? .loaded(books: books, isStale: isStale || enteredOffline),
            title: user?.displayName ?? "Library",
            onRetry: { Task { await load() } },
            onSignOut: onSignOut
        )
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }

        user = try? await environment.auth.cachedUser()
        do {
            let fetch = try await environment.library.fetchBooks()
            books = fetch.books
            isStale = fetch.isStale
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Couldn't load your library."
        }
    }
}

/// The scaffold's rendering, with no state of its own.
///
/// Split out so the screenshot harness can render each state directly. `ImageRenderer` does not
/// run `.task`, so a view that loads its own data can only ever be captured mid-spinner -- which
/// would have made these screenshots useless in exactly the way Phase 0's blank ones were.
struct SignedInContent: View {

    enum State {
        case loading
        case loaded(books: [Book], isStale: Bool)
        case failed(String)
    }

    let state: State
    let title: String
    let onRetry: () -> Void
    let onSignOut: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .loading:
                    ProgressView().controlSize(.large)
                case .failed(let message):
                    failure(message)
                case .loaded(let books, let isStale):
                    list(books: books, isStale: isStale)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(IshiTheme.background)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sign Out", action: onSignOut).font(.subheadline)
                }
            }
        }
        // Dark until the settings drawer lands and the user's own `theme` key from library-prefs
        // can drive this, matching the Android build's default.
        .ishiTheme(mode: .dark, accentColor: nil)
    }

    private func list(books: [Book], isStale: Bool) -> some View {
        List {
            if isStale {
                // Said plainly rather than shown as an icon: undownloaded books cannot be opened
                // in this state, and a user who does not know why is left guessing.
                Label(
                    "Offline \u{2014} showing your saved library",
                    systemImage: "wifi.exclamationmark"
                )
                .font(.footnote)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
            }

            Section("\(books.count) book\(books.count == 1 ? "" : "s")") {
                ForEach(books) { book in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(book.title)
                            .font(.body)
                            .foregroundStyle(IshiTheme.onSurface)
                        Text(book.author)
                            .font(.caption)
                            .foregroundStyle(IshiTheme.onSurfaceVariant)
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(IshiTheme.onSurfaceVariant)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
                .multilineTextAlignment(.center)
            Button("Try Again", action: onRetry)
                .font(.subheadline)
        }
        .padding(32)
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
