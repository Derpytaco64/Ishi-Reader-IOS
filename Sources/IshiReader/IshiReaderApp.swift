import SwiftUI

@main
struct IshiReaderApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                // Dark by default, matching the Android app's app-wide dark mode. Not forced via
                // the Info.plist's UIUserInterfaceStyle, because the login screen has to be able
                // to honour the server's own `api/settings/login-theme-mode` value (Phase 2).
                .preferredColorScheme(.dark)
        }
    }
}
