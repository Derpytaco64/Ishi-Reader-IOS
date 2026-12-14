import SwiftUI
import UIKit

/// The app's palette.
///
/// Android's `IshiReaderTheme` is built on Material You: `dynamicDarkColorScheme(context)` derives
/// a whole tonal palette from the system wallpaper, and the user's accent choice retints `primary`
/// on top of it. iOS has no equivalent -- there is no API to read the wallpaper or generate a
/// tonal palette -- so this is a fixed palette in both appearances, keeping the part of the
/// Android behaviour that actually matters: **the user's accent override from the settings
/// drawer**, which is a real stored preference and must survive the port.
///
/// Every colour here adapts to light and dark on its own, through `UIColor`'s trait-aware
/// initialiser, so no view has to branch on `colorScheme` and no theme object has to be threaded
/// through the environment. The roles are named after Material's, because that is what the ported
/// Kotlin call sites ask for and a rename at every site would make the two impossible to compare.
public enum IshiTheme {

    /// `#1B1B1F` -- the one real brand constant in the Android project. It is the launcher icon's
    /// background (`ic_launcher_background.xml`) and the splash background
    /// (`windowSplashScreenBackground` in `themes.xml`), chosen there so a cold start does not
    /// flash a lighter colour before the app's own dark surface takes over.
    ///
    /// Deliberately *not* appearance-adaptive: it is the splash colour, and matching it exactly is
    /// the whole point. `background` is the adaptive one views should normally use.
    public static let surface = Color(hex: 0x1B1B1F)

    /// An iOS-only decision, not a ported value: Android has no hardcoded accent at all, because
    /// Material You supplies one. This renders the README's "gold accent" as a concrete default
    /// for a platform that cannot derive one. Overridden by the user's own choice when they have
    /// made one.
    public static let defaultAccent = Color(hex: 0xD4AF37)

    // MARK: - Surfaces

    /// The page behind everything. Dark matches `surface` so the splash does not visibly hand over.
    public static let background = Color(light: 0xFBF8F3, dark: 0x1B1B1F)
    /// Cards, sheets and rows sitting on `background`.
    public static let surfaceElevated = Color(light: 0xFFFFFF, dark: 0x25252A)
    /// A recessed or secondary fill -- search fields, chips, empty cover placeholders.
    public static let surfaceVariant = Color(light: 0xEFE9E0, dark: 0x2F2F35)

    // MARK: - Content

    public static let onSurface = Color(light: 0x1B1B1F, dark: 0xF2EFEA)
    /// Supporting text: authors, counts, captions.
    public static let onSurfaceVariant = Color(light: 0x5F5B55, dark: 0xA8A49E)
    /// Hairlines and borders.
    public static let outline = Color(light: 0xD8D1C7, dark: 0x3C3C43)

    public static let error = Color(light: 0xB3261E, dark: 0xF2B8B5)

    /// What goes *on* `error` when it is used as a fill rather than as text.
    ///
    /// The error colour inverts between schemes -- a deep red on light, a pale pink on dark --
    /// so a label fixed at white is crisp in one scheme and nearly invisible in the other, which
    /// is what the first capture of the Overwrite button showed.
    public static let onError = Color(light: 0xFFFFFF, dark: 0x601410)

    // MARK: - Accent-derived

    /// Avatar and cover placeholders -- a tinted fill that reads as "something belongs here".
    public static let accentContainer = Color(light: 0xE8E0CC, dark: 0x3A3426)
    public static let onAccentContainer = Color(light: 0x4A3F1C, dark: 0xE9DFC3)

    /// Turns a stored `"#RRGGBB"` accent into a colour, falling back to the app default.
    ///
    /// The fallback is not cosmetic. The value comes from a freeform server blob that the website
    /// also writes, so a malformed or missing string has to degrade rather than render nothing --
    /// an app whose accent silently became clear would look broken everywhere at once.
    public static func accent(_ stored: String?) -> Color {
        guard let stored, let color = Color(hexString: stored) else { return defaultAccent }
        return color
    }

    /// Text and glyphs that sit *on* the accent -- a filled button's label.
    ///
    /// Picked by luminance rather than fixed, because the accent is chosen from a colour wheel
    /// and can be anything. Hardcoding black suits the gold default and makes a navy or maroon
    /// accent produce an unreadable button; this is the difference between a theme setting being
    /// fun and being a trap.
    public static func onAccent(_ stored: String?) -> Color {
        (Color(hexString: stored ?? "") ?? defaultAccent).isLight ? .black : .white
    }
}

// MARK: - Colour helpers

public extension Color {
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

    /// One colour that resolves differently per appearance, so call sites never branch on
    /// `colorScheme` and the two variants are declared next to each other where they can be
    /// compared.
    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { traits in
            UIColor(Color(hex: traits.userInterfaceStyle == .dark ? dark : light))
        })
    }

    /// Parses the `"#RRGGBB"` form the server and the website both store.
    ///
    /// Lenient about the leading `#` and about case, because the value is typed by a human into
    /// the website's colour field as often as it is picked from a wheel. Returns nil for anything
    /// else rather than guessing -- `IshiTheme.accent(_:)` is where the fallback decision lives.
    init?(hexString: String) {
        var text = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        // #RGB shorthand, which CSS allows and the website's field therefore accepts.
        if text.count == 3 {
            text = text.map { "\($0)\($0)" }.joined()
        }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(hex: value)
    }

    /// The `"#RRGGBB"` form, for writing a picked colour back to a stored setting.
    ///
    /// The exact inverse of ``init?(hexString:)``, so a value round-trips. Components are clamped
    /// before scaling because `UIColor` happily reports values outside 0-1 for a colour that came
    /// from a wide-gamut picker -- `SwiftUI.ColorPicker` on a recent device does exactly that, and
    /// unclamped `Int(1.03 * 255)` overflows the byte and wraps the channel to near-black.
    var hexString: String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return "#000000"
        }
        let channels = [red, green, blue].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2])
    }

    /// Whether black text reads better on this colour than white.
    ///
    /// Uses the WCAG relative-luminance coefficients rather than a plain RGB average: the eye is
    /// far more sensitive to green than to blue, so an average calls pure blue "light" and pure
    /// green "dark", which is backwards for both. The 0.5 threshold is the usual crossover.
    var isLight: Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return true
        }
        return (0.2126 * red + 0.7152 * green + 0.0722 * blue) > 0.5
    }
}

// MARK: - Applying the theme

public extension View {
    /// Applies the user's theme choice and accent.
    ///
    /// `ThemeMode.system` passes nil so the device decides, which is the whole point of that
    /// option -- forcing a scheme would make "System" mean "light".
    func ishiTheme(mode: ThemeMode, accentColor: String?) -> some View {
        self
            .tint(IshiTheme.accent(accentColor))
            .preferredColorScheme(mode.colorScheme)
    }
}

public extension ThemeMode {
    /// Nil for `.system`: SwiftUI treats nil as "inherit the device setting".
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
