import XCTest
@testable import IshiReader

/// These settings live in the server's library-prefs blob, shared with the website, so their key
/// strings are wire format. An unknown value has to degrade to a default rather than throw: the
/// website is free to add a theme or a shelf this build has never heard of, and an iOS user
/// should not lose their settings over it.
final class AppSettingsTests: XCTestCase {

    func testThemeModeKeysMatchTheServer() {
        XCTAssertEqual(ThemeMode.fromKey("system"), .system)
        XCTAssertEqual(ThemeMode.fromKey("light"), .light)
        XCTAssertEqual(ThemeMode.fromKey("dark"), .dark)
    }

    func testUnknownOrMissingThemeFallsBackToSystem() {
        XCTAssertEqual(ThemeMode.fromKey(nil), .system)
        XCTAssertEqual(ThemeMode.fromKey(""), .system)
        XCTAssertEqual(ThemeMode.fromKey("sepia"), .system)
        XCTAssertEqual(ThemeMode.fromKey("Dark"), .system, "keys are case-sensitive")
    }

    func testCoverSizeKeysAndWidths() {
        XCTAssertEqual(CoverSize.fromKey("small").minWidth, 100)
        XCTAssertEqual(CoverSize.fromKey("medium").minWidth, 130)
        XCTAssertEqual(CoverSize.fromKey("large").minWidth, 160)
        XCTAssertEqual(CoverSize.fromKey(nil), .medium)
        XCTAssertEqual(CoverSize.fromKey("172"), .medium, "the website writes a pixel width here")
    }

    func testHomeShelfOrderDefaultsToDeclarationOrder() {
        XCTAssertEqual(
            HomeShelfID.defaultOrder,
            [.continueReading, .lastSeriesRead, .recentlyAdded, .myLibrary]
        )
        XCTAssertEqual(HomeShelfID.fromKey("recentlyAdded"), .recentlyAdded)
        XCTAssertNil(HomeShelfID.fromKey("shelfTheWebsiteAddedLater"))
    }

    func testShelfDisplayNames() {
        XCTAssertEqual(HomeShelfID.continueReading.displayName, "Continue Reading")
        XCTAssertEqual(HomeShelfID.lastSeriesRead.displayName, "Last Series Read")
        XCTAssertEqual(HomeShelfID.recentlyAdded.displayName, "Recently Added")
        XCTAssertEqual(HomeShelfID.myLibrary.displayName, "My Library")
    }

    /// A shelf absent from the visibility map is visible. The map only ever records deliberate
    /// hides, so a shelf added in a later version shows up rather than silently staying hidden.
    func testShelvesAreVisibleUnlessExplicitlyHidden() {
        var settings = AppSettings()
        XCTAssertTrue(settings.isShelfVisible(.myLibrary))

        settings.shelfVisibility[.myLibrary] = false
        XCTAssertFalse(settings.isShelfVisible(.myLibrary))
        XCTAssertTrue(settings.isShelfVisible(.recentlyAdded))
    }

    func testDefaultsMatchTheAndroidBuild() {
        let settings = AppSettings()
        XCTAssertEqual(settings.theme, .system)
        XCTAssertNil(settings.accentColor)
        XCTAssertEqual(settings.coverSize, .medium)
        XCTAssertEqual(settings.shelfOrder, HomeShelfID.defaultOrder)
        XCTAssertTrue(settings.shelfVisibility.isEmpty)
    }
}
