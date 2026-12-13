import XCTest
import ReadiumNavigator
@testable import IshiReader

/// The mapping from the app's reading preferences onto Readium's.
///
/// Worth pinning headlessly because every one of these values ends up as a CSS custom property
/// inside a web view, which is the one part of the reader no test and no screenshot on this
/// project can look at. If the mapping is right, the page is right.
final class ReaderSettingsTests: XCTestCase {

    // MARK: - Themes

    /// The colours are the setting, so a transposed pair is a silent bug: the page would still
    /// render, in the wrong direction.
    func testEveryPresetThemeResolvesToItsOwnPair() {
        for theme in ReaderTheme.allCases where theme != .custom {
            let settings = ReaderSettings(theme: theme)
            XCTAssertEqual(settings.effectiveBackgroundHex, theme.backgroundHex, "\(theme)")
            XCTAssertEqual(settings.effectiveTextHex, theme.textHex, "\(theme)")
        }
    }

    func testNoThemeOverridesNothing() {
        let settings = ReaderSettings()

        XCTAssertNil(settings.effectiveBackgroundHex)
        XCTAssertNil(settings.effectiveTextHex)
        XCTAssertNil(settings.appearance)

        let preferences = settings.toEPUBPreferences()
        XCTAssertNil(preferences.backgroundColor)
        XCTAssertNil(preferences.textColor)
        XCTAssertNil(preferences.theme)
    }

    func testCustomUsesThePickedColours() {
        let settings = ReaderSettings(
            theme: .custom,
            customBackgroundHex: "#102030",
            customTextHex: "#E0D0C0"
        )

        XCTAssertEqual(settings.effectiveBackgroundHex, "#102030")
        XCTAssertEqual(settings.effectiveTextHex, "#E0D0C0")
    }

    /// Picking Custom before picking a colour must still render something legible rather than
    /// nothing, which is what the enum's own placeholder pair is for.
    func testCustomWithoutPickedColoursFallsBackToItsPlaceholder() {
        let settings = ReaderSettings(theme: .custom)

        XCTAssertEqual(settings.effectiveBackgroundHex, ReaderTheme.custom.backgroundHex)
        XCTAssertEqual(settings.effectiveTextHex, ReaderTheme.custom.textHex)
    }

    /// The appearance is what makes readium-css neutralise publisher-coloured headings and links;
    /// getting it backwards on a dark theme is exactly the bug it exists to prevent, and the two
    /// non-obvious cases are the dark ones that are not black.
    func testAppearanceFollowsTheBackground() {
        let expected: [ReaderTheme: Theme] = [
            .light: .light,
            .dark: .dark,
            .sepia: .light,
            .paper: .light,
            .contrast1: .dark,
            // #181842 -- a dark navy, not black.
            .contrast2: .dark,
            // #c5e7cd -- a pale green, which a naive "is the green channel high" test would also
            // get right, but a plain RGB average would call dark.
            .contrast3: .light,
        ]

        for (theme, appearance) in expected {
            XCTAssertEqual(ReaderSettings(theme: theme).appearance, appearance, "\(theme)")
        }
    }

    func testAppearanceFollowsACustomBackground() {
        let dark = ReaderSettings(theme: .custom, customBackgroundHex: "#1E1B2E", customTextHex: "#FFFFFF")
        let light = ReaderSettings(theme: .custom, customBackgroundHex: "#FDF6E3", customTextHex: "#333333")

        XCTAssertEqual(dark.appearance, .dark)
        XCTAssertEqual(light.appearance, .light)
    }

    /// Sepia is deliberately never used: it would put `mix-blend-mode: multiply` on every image
    /// in the book, which no other Ishi-Read client does.
    func testTheSepiaAppearanceIsNeverUsed() {
        for theme in ReaderTheme.allCases {
            XCTAssertNotEqual(ReaderSettings(theme: theme).appearance, .sepia, "\(theme)")
        }
    }

    /// A hex the parser cannot read leaves the appearance unset rather than guessing at one --
    /// which is the same state as "no theme chosen", and so renders the book's own styling.
    func testAnUnreadableCustomColourLeavesTheAppearanceUnset() {
        let settings = ReaderSettings(
            theme: .custom,
            customBackgroundHex: "not a colour",
            customTextHex: "#000000"
        )

        XCTAssertNil(settings.appearance)
    }

    // MARK: - Preferences

    func testEveryFieldReachesThePreferences() {
        let settings = ReaderSettings(
            theme: .dark,
            fontFamily: .openDyslexic,
            fontSize: 1.4,
            textAlign: .justify,
            lineHeight: .relaxed,
            paragraphSpacing: 0.5,
            paragraphIndent: 1.2,
            wordSpacing: 0.3,
            letterSpacing: 0.1,
            hyphens: true,
            publisherStyles: false,
            layout: .scrolled,
            columnCount: .two,
            pageMargins: 1.5
        )

        let preferences = settings.toEPUBPreferences()

        XCTAssertEqual(preferences.backgroundColor, ReadiumNavigator.Color(hex: "#000000"))
        XCTAssertEqual(preferences.textColor, ReadiumNavigator.Color(hex: "#FEFEFE"))
        XCTAssertEqual(preferences.theme, .dark)
        XCTAssertEqual(preferences.fontFamily, .openDyslexic)
        XCTAssertEqual(preferences.fontSize, 1.4)
        XCTAssertEqual(preferences.textAlign, .justify)
        XCTAssertEqual(preferences.lineHeight, ReaderLineHeight.relaxed.value)
        XCTAssertEqual(preferences.paragraphSpacing, 0.5)
        XCTAssertEqual(preferences.paragraphIndent, 1.2)
        XCTAssertEqual(preferences.wordSpacing, 0.3)
        XCTAssertEqual(preferences.letterSpacing, 0.1)
        XCTAssertEqual(preferences.hyphens, true)
        XCTAssertEqual(preferences.publisherStyles, false)
        XCTAssertEqual(preferences.columnCount, .two)
        XCTAssertEqual(preferences.pageMargins, 1.5)
    }

    /// `scroll` is a boolean on Readium's side and an enum on this one, which is the one mapping
    /// in the whole table where a wrong answer is a plausible typo rather than a visible mistake.
    func testTheLayoutBecomesTheScrollFlag() {
        XCTAssertEqual(ReaderSettings(layout: .paginated).toEPUBPreferences().scroll, false)
        XCTAssertEqual(ReaderSettings(layout: .scrolled).toEPUBPreferences().scroll, true)
    }

    /// An EPUB's own metadata decides its direction, and spreads are a fixed-layout concern. Both
    /// are Phase 7's to set, for comics, and submitting either here would override a book that
    /// knows better than this app does.
    func testDirectionAndSpreadAreLeftToThePublication() {
        let preferences = ReaderSettings(theme: .dark, layout: .scrolled).toEPUBPreferences()

        XCTAssertNil(preferences.readingProgression)
        XCTAssertNil(preferences.spread)
    }

    /// Readium defaults `publisherStyles` *on*, which would make most of the sheet do nothing.
    func testPublisherStylesStartOff() {
        XCTAssertEqual(ReaderSettings().publisherStyles, false)
        XCTAssertEqual(ReaderSettings().toEPUBPreferences().publisherStyles, false)
    }

    // MARK: - Ranges

    /// Every default sits inside the range the sheet can move it through. A default outside its
    /// own slider's bounds would be snapped on first touch, changing the page for no reason.
    func testDefaultsSitInsideTheirRanges() {
        let settings = ReaderSettings()

        XCTAssertTrue(ReaderSettingRange.fontSize.contains(settings.fontSize))
        XCTAssertTrue(ReaderSettingRange.verticalMargin.contains(settings.verticalMargin))
        XCTAssertTrue(ReaderSettingRange.pageMargins.contains(1.0), "the Default label's value")
        for line in ReaderLineHeight.allCases {
            XCTAssertTrue((1.0 ... 2.0).contains(line.value), "\(line) is outside Readium's range")
        }
    }

    // MARK: - Persistence shape

    func testSettingsRoundTripThroughJSON() throws {
        let settings = ReaderSettings(
            theme: .contrast2,
            customBackgroundHex: "#010203",
            customTextHex: "#F0F0F0",
            fontFamily: .monospace,
            fontSize: 2.2,
            textAlign: .start,
            lineHeight: .compact,
            paragraphSpacing: 0.8,
            paragraphIndent: 0.4,
            wordSpacing: 0.2,
            letterSpacing: 0.05,
            hyphens: false,
            publisherStyles: true,
            layout: .scrolled,
            columnCount: .one,
            pageMargins: 2.1,
            verticalMargin: 24
        )

        let decoded = try IshiJSON.decode(
            ReaderSettings.self,
            from: IshiJSON.encode(settings)
        )

        XCTAssertEqual(decoded, settings)
    }

    /// A blob written by a build with fewer fields must not throw away everything the reader has
    /// chosen -- which is what the synthesised `init(from:)` would do the first time this struct
    /// grows a non-optional field.
    func testABlobMissingFieldsDecodesWithDefaults() throws {
        let partial = Data(#"{"fontSize":1.8,"theme":"sepia"}"#.utf8)

        let decoded = try IshiJSON.decode(ReaderSettings.self, from: partial)

        XCTAssertEqual(decoded.fontSize, 1.8)
        XCTAssertEqual(decoded.theme, .sepia)
        XCTAssertEqual(decoded.layout, .paginated)
        XCTAssertEqual(decoded.columnCount, .auto)
        XCTAssertEqual(decoded.publisherStyles, false)
        XCTAssertEqual(decoded.verticalMargin, 0)
    }

    /// And a blob written by a *newer* build has to survive too, for a sideloaded app where
    /// downgrading is one SideStore refresh away.
    func testABlobWithUnknownFieldsStillDecodes() throws {
        let future = Data(#"{"fontSize":1.1,"somethingNew":"yes","positionDisplayMode":"PAGE"}"#.utf8)

        let decoded = try IshiJSON.decode(ReaderSettings.self, from: future)

        XCTAssertEqual(decoded.fontSize, 1.1)
    }

    /// The enums are persisted by name, so a rename would silently reset the setting rather than
    /// fail -- the same warning the Android model carries. These are the stored spellings.
    func testEnumsArePersistedByTheirKnownNames() throws {
        XCTAssertEqual(ReaderTheme.contrast1.rawValue, "contrast1")
        XCTAssertEqual(ReaderFontFamily.sansSerif.rawValue, "sansSerif")
        XCTAssertEqual(ReaderLineHeight.relaxed.rawValue, "relaxed")
        XCTAssertEqual(ReaderTextAlign.justify.rawValue, "justify")
        XCTAssertEqual(ReaderLayout.scrolled.rawValue, "scrolled")
        XCTAssertEqual(ReaderColumnCount.two.rawValue, "two")
    }
}
