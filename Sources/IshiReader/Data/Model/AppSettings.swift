import Foundation

// These live under library-prefs' freeform blob rather than on the device, so they follow the
// user across devices and reinstalls -- same as customShelves and continueReadingDismissed.

public enum ThemeMode: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark

    /// Unknown or missing falls back to `.system`, matching Kotlin's `fromKey`. The website is
    /// free to add a value this build has never heard of.
    public static func fromKey(_ key: String?) -> ThemeMode {
        guard let key, let mode = ThemeMode(rawValue: key) else { return .system }
        return mode
    }

    public var key: String { rawValue }
}

public enum CoverSize: String, Codable, CaseIterable, Sendable {
    case small
    case medium
    case large

    public static func fromKey(_ key: String?) -> CoverSize {
        guard let key, let size = CoverSize(rawValue: key) else { return .medium }
        return size
    }

    public var key: String { rawValue }

    /// Minimum cover width in points, driving the adaptive grid. Same three values the Android
    /// build uses as dp.
    public var minWidth: Double {
        switch self {
        case .small: return 100
        case .medium: return 130
        case .large: return 160
        }
    }

    /// Whole columns for Home's "wraps to a grid" shelves. The library's grid is adaptive and
    /// derives its own column count from `minWidth`; Home's My Library shelf sits inside an outer
    /// scroll view, so it lays out fixed rows instead and needs the count stated.
    public var homeGridColumns: Int {
        switch self {
        case .small: return 4
        case .medium: return 3
        case .large: return 2
        }
    }
}

/// The Home tab's shelves. Declaration order is default display order, matching how
/// customShelves' own array order doubles as its display order.
public enum HomeShelfID: String, Codable, CaseIterable, Sendable, Identifiable {
    case continueReading
    case lastSeriesRead
    case recentlyAdded
    case myLibrary

    public var id: String { rawValue }
    public var key: String { rawValue }

    public var displayName: String {
        switch self {
        case .continueReading: return "Continue Reading"
        case .lastSeriesRead: return "Last Series Read"
        case .recentlyAdded: return "Recently Added"
        case .myLibrary: return "My Library"
        }
    }

    public static func fromKey(_ key: String) -> HomeShelfID? { HomeShelfID(rawValue: key) }

    public static var defaultOrder: [HomeShelfID] { allCases }
}

/// `accentColor` is a "#RRGGBB" string (or nil for the app's own default) rather than a SwiftUI
/// `Color`: this type is shared with the repository layer, which has no business depending on a
/// UI graphics type.
public struct AppSettings: Hashable, Sendable {
    public var theme: ThemeMode
    public var accentColor: String?
    public var coverSize: CoverSize
    public var shelfOrder: [HomeShelfID]
    public var shelfVisibility: [HomeShelfID: Bool]

    public init(
        theme: ThemeMode = .system,
        accentColor: String? = nil,
        coverSize: CoverSize = .medium,
        shelfOrder: [HomeShelfID] = HomeShelfID.defaultOrder,
        shelfVisibility: [HomeShelfID: Bool] = [:]
    ) {
        self.theme = theme
        self.accentColor = accentColor
        self.coverSize = coverSize
        self.shelfOrder = shelfOrder
        self.shelfVisibility = shelfVisibility
    }

    public func isShelfVisible(_ id: HomeShelfID) -> Bool { shelfVisibility[id] ?? true }
}
