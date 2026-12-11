import SwiftUI

private struct AppSettingsKey: EnvironmentKey {
    static let defaultValue = AppSettings()
}

public extension EnvironmentValues {
    /// The user's stored display preferences -- theme, accent, cover size, shelf order.
    ///
    /// Ports Android's `LocalAppSettings`. These live in the server's library-prefs blob, so they
    /// follow the user across devices; the environment is just how they reach a view that is
    /// several containers deep without every screen in between having to forward them.
    ///
    /// The default is the stock settings rather than nil, so a preview or a screenshot renders the
    /// same way the app does before the first prefs fetch returns.
    var appSettings: AppSettings {
        get { self[AppSettingsKey.self] }
        set { self[AppSettingsKey.self] = newValue }
    }
}

public extension View {
    func appSettings(_ settings: AppSettings) -> some View {
        environment(\.appSettings, settings)
    }
}
