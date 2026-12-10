import SwiftUI

/// Android's `IshiReaderTheme` builds on Material You dynamic colour (`dynamicDarkColorScheme`),
/// which has no iOS equivalent -- there is no API to derive a tonal palette from the system
/// wallpaper. iOS therefore ships a fixed base palette and keeps the behaviour that actually
/// matters for parity: the user's accent override from the settings drawer colour wheel, retinting
/// the primary colour on top of the base scheme. That override lands in Phase 2 with preferences.
enum IshiTheme {
    /// `#1B1B1F` -- the one real brand constant in the Android project. It is the launcher icon's
    /// background (`ic_launcher_background.xml`) and the splash background
    /// (`windowSplashScreenBackground` in `themes.xml`), chosen there so cold start doesn't flash
    /// a lighter colour before the app's own dark surface takes over.
    static let surface = Color(hex: 0x1B1B1F)

    /// An iOS-only decision, not a ported value: Android has no hardcoded accent at all, because
    /// Material You supplies one and the user can override it. This renders the README's "gold
    /// accent" as a concrete default for the platform that can't derive one.
    static let defaultAccent = Color(hex: 0xD4AF37)
}

extension Color {
    /// `Color(hex: 0x1B1B1F)` -- mirrors how the Android source writes colours as `0xFF1B1B1F`
    /// literals, so ported values stay visually comparable to their Kotlin originals.
    init(hex: UInt32, opacity: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: opacity
        )
    }
}
