import SwiftUI

/// The website's Jellyfin-style login -- pick a profile, then its password -- plus a server-entry
/// step the website does not need, because it is served by the instance it talks to and this app
/// is not.
public struct LoginScreen: View {

    @State private var model: LoginViewModel
    private let onSignedIn: (_ offline: Bool) -> Void

    public init(model: LoginViewModel, onSignedIn: @escaping (_ offline: Bool) -> Void) {
        self._model = State(initialValue: model)
        self.onSignedIn = onSignedIn
    }

    public var body: some View {
        ZStack {
            IshiTheme.background.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {
                    Spacer(minLength: 24)
                    logo

                    switch model.stage {
                    case .server: serverStage
                    case .pick: pickStage
                    case .password: passwordStage
                    case .setup: setupStage
                    }

                    Spacer(minLength: 24)
                }
                .frame(maxWidth: .infinity)
                // Centred by the Spacers above and below, but kept inside a ScrollView: the
                // keyboard covers over half a small screen once a password field is focused.
                .padding(.horizontal, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .ishiTheme(mode: model.themeMode, accentColor: model.accentColor)
        .task { await model.start() }
        .onChange(of: model.isSignedIn) { _, signedIn in
            if signedIn { onSignedIn(model.enteredOffline) }
        }
    }

    private var logo: some View {
        Image(systemName: "book.closed.fill")
            .font(.system(size: 44, weight: .light))
            .foregroundStyle(IshiTheme.accent(model.accentColor))
            .frame(width: 88, height: 88)
            .background(IshiTheme.accentContainer, in: Circle())
    }

    // MARK: - Server

    private var serverStage: some View {
        VStack(spacing: 16) {
            Text("Connect to your server")
                .font(.title2.weight(.semibold))
                .foregroundStyle(IshiTheme.onSurface)

            Text("Sign in to your self-hosted Ishi-Read server")
                .font(.subheadline)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
                .multilineTextAlignment(.center)

            TextField("reader.example.com", text: $model.serverURL)
                .textFieldStyle(.plain)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { Task { await model.connect() } }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(IshiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(IshiTheme.onSurface)

            // Said here rather than only in an error, because typing a bare LAN address is the
            // normal case for this app and https is what gets assumed.
            Text("https is assumed unless you type http://")
                .font(.caption)
                .foregroundStyle(IshiTheme.onSurfaceVariant)

            errorText(model.connectError)

            primaryButton(
                model.isConnecting ? "Connecting\u{2026}" : "Continue",
                enabled: !model.isConnecting
            ) {
                await model.connect()
            }
        }
        .frame(maxWidth: 360)
    }

    // MARK: - Account picker

    private var pickStage: some View {
        VStack(spacing: 20) {
            Text("Who's reading?")
                .font(.title2.weight(.semibold))
                .foregroundStyle(IshiTheme.onSurface)

            if model.users.isEmpty {
                Text("No accounts on this server yet.")
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
            } else {
                // A wrapping grid rather than a list: an instance normally has a handful of
                // accounts and they read as a set of faces, the way the website shows them.
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 20)],
                    spacing: 20
                ) {
                    ForEach(model.users) { user in
                        Button {
                            model.select(user)
                        } label: {
                            VStack(spacing: 8) {
                                AvatarCircle(
                                    name: user.displayName,
                                    url: model.avatarURL(for: user),
                                    diameter: 72
                                )
                                Text(user.displayName)
                                    .font(.subheadline)
                                    .foregroundStyle(IshiTheme.onSurface)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            errorText(model.connectError)

            Button("Change server") { model.changeServer() }
                .font(.subheadline)
        }
        .frame(maxWidth: 480)
    }

    // MARK: - Password

    @ViewBuilder
    private var passwordStage: some View {
        if let user = model.selectedUser {
            VStack(spacing: 16) {
                AvatarCircle(
                    name: user.displayName,
                    url: model.avatarURL(for: user),
                    diameter: 96
                )
                Text(user.displayName)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(IshiTheme.onSurface)

                secureField("Password", text: $model.password) {
                    await model.submitLogin()
                }

                // Spelled out because it is genuinely true and genuinely surprising: an account
                // that has never had a password signs in with this left empty.
                Text("Leave blank if this account has no password yet")
                    .font(.caption)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
                    .multilineTextAlignment(.center)

                errorText(model.error, detail: model.lockoutMessage)

                HStack(spacing: 12) {
                    Button("Back") { model.backToPicker() }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)

                    primaryButton(
                        model.isSubmitting ? "Signing in\u{2026}" : "Sign In",
                        enabled: !model.isSubmitting
                    ) {
                        await model.submitLogin()
                    }
                }
            }
            .frame(maxWidth: 360)
        }
    }

    // MARK: - First-time password setup

    @ViewBuilder
    private var setupStage: some View {
        if let user = model.selectedUser {
            VStack(spacing: 16) {
                AvatarCircle(
                    name: user.displayName,
                    url: model.avatarURL(for: user),
                    diameter: 96
                )
                Text("Set a password for \(user.displayName)")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(IshiTheme.onSurface)
                    .multilineTextAlignment(.center)

                Text("This account doesn't have one yet.")
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)

                secureField("New password", text: $model.password, isNew: true)
                secureField("Confirm password", text: $model.confirmPassword, isNew: true) {
                    await model.submitSetup()
                }

                errorText(model.error)

                HStack(spacing: 12) {
                    Button("Back") { model.backToPicker() }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)

                    primaryButton(
                        model.isSubmitting ? "Saving\u{2026}" : "Set Password",
                        enabled: !model.isSubmitting
                    ) {
                        await model.submitSetup()
                    }
                }
            }
            .frame(maxWidth: 360)
        }
    }

    // MARK: - Pieces

    private func secureField(
        _ label: String,
        text: Binding<String>,
        isNew: Bool = false,
        onSubmit: (() async -> Void)? = nil
    ) -> some View {
        SecureField(label, text: text)
            .textFieldStyle(.plain)
            // `.newPassword` asks the keychain to offer a strong password; `.password` asks it to
            // fill an existing one. Using the wrong one makes autofill unhelpful in both cases.
            .textContentType(isNew ? .newPassword : .password)
            .submitLabel(.go)
            .onSubmit { if let onSubmit { Task { await onSubmit() } } }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(IshiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(IshiTheme.onSurface)
    }

    private func primaryButton(
        _ title: String,
        enabled: Bool,
        action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(title)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
        }
        .buttonStyle(.plain)
        .background(
            IshiTheme.accent(model.accentColor).opacity(enabled ? 1 : 0.4),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .foregroundStyle(IshiTheme.onAccent(model.accentColor))
        .disabled(!enabled)
    }

    @ViewBuilder
    private func errorText(_ message: String?, detail: String? = nil) -> some View {
        if let message {
            VStack(spacing: 2) {
                Text(message)
                if let detail {
                    Text(detail)
                }
            }
            .font(.footnote)
            .foregroundStyle(IshiTheme.error)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
    }
}
