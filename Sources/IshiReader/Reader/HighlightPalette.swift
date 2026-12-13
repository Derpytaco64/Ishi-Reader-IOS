import SwiftUI
import UIKit

/// The website's fixed five-swatch highlight palette, from `highlightColors.ts`.
///
/// A fixed set rather than a colour picker, on every client: the id string is what is stored, so
/// a highlight made here is the same yellow on the website and on Android. A free picker would
/// store a hex the other two cannot name.
public enum HighlightColor: String, CaseIterable, Identifiable, Sendable {
    case yellow
    case green
    case blue
    case pink
    case purple

    public var id: String { rawValue }

    /// Written the way the Android source writes colours, so the two can be read side by side.
    public var hex: UInt32 {
        switch self {
        case .yellow: return 0xFFE066
        case .green: return 0xA0E6A0
        case .blue: return 0x9CC9FF
        case .pink: return 0xFFB3D1
        case .purple: return 0xD3B3FF
        }
    }

    public var color: Color { Color(hex: hex) }

    public var uiColor: UIColor { AnnotationTint.uiColor(hex) }

    /// What a new highlight gets when the reader taps "Highlight" without choosing.
    public static let fallback = HighlightColor.yellow

    /// A stored colour id as one of the five. Anything unrecognised -- a hex written by a client
    /// that did have a picker, say -- reads as the default rather than vanishing from the page.
    public init(id: String?) {
        self = HighlightColor(rawValue: id ?? "") ?? .fallback
    }
}

/// The three decoration tints that are *not* user-pickable, kept apart from the palette above so
/// none of them can be chosen for a highlight by mistake.
public enum AnnotationTint {
    /// Notes. `NOTE_DECORATION_HEX` on the website -- a neutral grey, deliberately outside the
    /// palette, because a note is not a highlight and should not look like one.
    public static let note: UInt32 = 0xB0B0B0

    /// Bookmarks. Light orange, also outside the palette, so a bookmarked passage still reads as
    /// distinct from a highlighted one.
    public static let bookmark: UInt32 = 0xFFCC80

    /// The brief post-jump flash. Bright, and the furthest thing here from any of the five, so it
    /// reads as transient feedback rather than as something the reader just created.
    public static let flash: UInt32 = 0xFF5722

    /// Built from components rather than by wrapping a `SwiftUI.Color`, because equality is
    /// load-bearing here and not merely tidy: a decoration's tint is part of the decoration, and
    /// the navigator decides whether to redraw anything by comparing the list it is given against
    /// the list it is holding. Two `UIColor`s with the same components in the same space compare
    /// equal; what `UIColor(Color(...))` hands back is a wrapper whose equality is its own
    /// business, and an unforced redraw that looked like a change would rewrite every decoration
    /// on the page at every page turn.
    public static func uiColor(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
