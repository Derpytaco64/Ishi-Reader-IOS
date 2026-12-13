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

    /// The field exists here now, and `"PAGE"` is Android's spelling of it rather than this
    /// build's -- which stands in for the real case: a newer build writes an enum case this one
    /// does not have. One unreadable word must cost one setting, not every setting, because this
    /// is a single JSON blob and a throw takes the whole thing.
    func testAnUnreadableEnumValueCostsOnlyThatSetting() throws {
        let blob = Data(#"""
        {"fontSize":1.4,"theme":"sepia","positionDisplayMode":"PAGE","layout":"SCROLLED"}
        """#.utf8)

        let decoded = try IshiJSON.decode(ReaderSettings.self, from: blob)

        XCTAssertEqual(decoded.fontSize, 1.4)
        XCTAssertEqual(decoded.theme, .sepia)
        XCTAssertEqual(decoded.positionDisplayMode, .off, "should fall back to its own default")
        XCTAssertEqual(decoded.layout, .paginated, "should fall back to its own default")
    }

    /// The same protection for a field whose value is the wrong JSON *type*, which is what a
    /// hand-edited blob or a changed field type looks like.
    func testAFieldOfTheWrongTypeCostsOnlyThatSetting() throws {
        let blob = Data(#"{"fontSize":"big","verticalMargin":true,"theme":"dark"}"#.utf8)

        let decoded = try IshiJSON.decode(ReaderSettings.self, from: blob)

        XCTAssertEqual(decoded.fontSize, 1.0)
        XCTAssertEqual(decoded.verticalMargin, 0)
        XCTAssertEqual(decoded.theme, .dark)
    }

    /// The footer's own fields round-trip, since they are the ones just added.
    func testThePositionSettingsRoundTrip() throws {
        let settings = ReaderSettings(
            showChapterTitle: true,
            positionDisplayMode: .custom,
            positionDisplayAlignment: .right,
            positionPercentSlot: .left,
            positionBookPageSlot: .off,
            positionChapterPageSlot: .center,
            positionSlotsUseMiddot: true
        )

        let decoded = try IshiJSON.decode(ReaderSettings.self, from: IshiJSON.encode(settings))

        XCTAssertEqual(decoded, settings)
    }

    /// Defaults, which the sheet's Reset compares against: the footer is off, and the slots are
    /// already arranged for the case custom exists to serve.
    func testThePositionDefaults() {
        let settings = ReaderSettings()
        XCTAssertFalse(settings.showChapterTitle)
        XCTAssertEqual(settings.positionDisplayMode, .off)
        XCTAssertEqual(settings.positionDisplayAlignment, .center)
        XCTAssertEqual(settings.positionPercentSlot, .center)
        XCTAssertEqual(settings.positionBookPageSlot, .center)
        XCTAssertEqual(settings.positionChapterPageSlot, .right)
        XCTAssertFalse(settings.positionSlotsUseMiddot)
    }

    /// The footer's arrangement must never key the page-count cache: it changes how a number is
    /// shown, not where a word falls on the page, and the fingerprint is what decides whether a
    /// finished sweep of a long book is thrown away.
    func testTheFooterSettingsDoNotChangeTheFingerprint() {
        var settings = ReaderSettings()
        let before = settings.layoutFingerprint(width: 393, height: 852)

        settings.showChapterTitle = true
        settings.positionDisplayMode = .custom
        settings.positionDisplayAlignment = .left
        settings.positionPercentSlot = .off
        settings.positionBookPageSlot = .left
        settings.positionChapterPageSlot = .off
        settings.positionSlotsUseMiddot = true

        XCTAssertEqual(settings.layoutFingerprint(width: 393, height: 852), before)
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
        XCTAssertEqual(PositionDisplayMode.chapterPagePercent.rawValue, "chapterPagePercent")
        XCTAssertEqual(PositionDisplayAlignment.center.rawValue, "center")
        XCTAssertEqual(PositionSlot.off.rawValue, "off")
    }
}

/// The cache key for a page-count sweep. Getting this wrong is not a crash -- it is either a
/// sweep that is redone for no reason, or worse, page numbers from a layout the reader is not
/// looking at.
final class ReaderSettingsFingerprintTests: XCTestCase {

    private let size = (width: 393.0, height: 852.0)

    private func fingerprint(
        _ settings: ReaderSettings,
        width: Double? = nil,
        height: Double? = nil
    ) -> String {
        settings.layoutFingerprint(width: width ?? size.width, height: height ?? size.height)
    }

    func testTheSameSettingsGiveTheSameFingerprint() {
        let a = ReaderSettings(fontFamily: .serif, fontSize: 1.2, lineHeight: .normal)
        let b = ReaderSettings(fontFamily: .serif, fontSize: 1.2, lineHeight: .normal)

        XCTAssertEqual(fingerprint(a), fingerprint(b))
    }

    /// Every field that can move a page break has to change the key. A miss here serves a stale
    /// sweep, which shows wrong page numbers rather than merely slow ones.
    func testEveryLayoutAffectingFieldChangesTheFingerprint() {
        let base = ReaderSettings()
        let variants: [(String, ReaderSettings)] = [
            ("fontFamily", ReaderSettings(fontFamily: .monospace)),
            ("fontSize", ReaderSettings(fontSize: 1.1)),
            ("textAlign", ReaderSettings(textAlign: .justify)),
            ("lineHeight", ReaderSettings(lineHeight: .relaxed)),
            ("paragraphSpacing", ReaderSettings(paragraphSpacing: 0.3)),
            ("paragraphIndent", ReaderSettings(paragraphIndent: 0.4)),
            ("wordSpacing", ReaderSettings(wordSpacing: 0.2)),
            ("letterSpacing", ReaderSettings(letterSpacing: 0.1)),
            ("hyphens", ReaderSettings(hyphens: true)),
            ("publisherStyles", ReaderSettings(publisherStyles: true)),
            ("layout", ReaderSettings(layout: .scrolled)),
            ("columnCount", ReaderSettings(columnCount: .two)),
            ("pageMargins", ReaderSettings(pageMargins: 2.0)),
            ("verticalMargin", ReaderSettings(verticalMargin: 16)),
        ]

        for (field, variant) in variants {
            XCTAssertNotEqual(
                fingerprint(base), fingerprint(variant),
                "\(field) does not reach the fingerprint, so a sweep would be reused across it"
            )
        }
    }

    /// Column count is in the fingerprint where Android's has no such field -- its toolkit only
    /// offered Auto. One column and two are a factor-of-two difference in the page count, so
    /// this is the entry that would be most visibly wrong if it were missing.
    func testColumnCountIsPartOfTheFingerprint() {
        XCTAssertNotEqual(
            fingerprint(ReaderSettings(columnCount: .one)),
            fingerprint(ReaderSettings(columnCount: .two))
        )
    }

    /// The viewport is as much a layout input as any setting, which is why rotating the device
    /// re-sweeps instead of reusing the portrait measurement.
    func testTheViewportSizeIsPartOfTheFingerprint() {
        let settings = ReaderSettings()

        XCTAssertNotEqual(fingerprint(settings), fingerprint(settings, width: 852, height: 393))
        XCTAssertNotEqual(fingerprint(settings), fingerprint(settings, height: 800))
    }

    /// Colours do not reflow text. Re-sweeping a 500-resource book because the reader picked
    /// Sepia would be minutes of work for an identical answer.
    func testTheThemeIsNotPartOfTheFingerprint() {
        let light = ReaderSettings(theme: .light)
        let dark = ReaderSettings(theme: .dark, customBackgroundHex: "#123456")

        XCTAssertEqual(fingerprint(light), fingerprint(dark))
        XCTAssertEqual(fingerprint(light), fingerprint(ReaderSettings()))
    }

    /// Formatting, not interpolation: a `Double`'s default description is shortest-round-trip, so
    /// an arithmetic result that is visually 1.5 can print as `1.5000000000000002` and miss its
    /// own cache entry on the very next open.
    ///
    /// The drifting value is built the way the sheet actually produces one -- eight 0.1 steps up
    /// from the slider's 0.7 minimum, applied one at a time. Written as a single expression the
    /// compiler folds it and the errors cancel exactly, which is a good reminder that this
    /// hazard is about accumulation rather than about any one sum.
    func testArithmeticNoiseDoesNotChangeTheFingerprint() {
        var stepped = ReaderSettingRange.fontSize.lowerBound
        for _ in 0 ..< 8 { stepped += ReaderSettingRange.fontSizeStep }

        XCTAssertNotEqual(stepped, 1.5, "the premise of this test is floating-point drift")

        XCTAssertEqual(
            fingerprint(ReaderSettings(fontSize: 1.5)),
            fingerprint(ReaderSettings(fontSize: stepped))
        )
    }

    /// An unset field and a set one must not collide -- "no alignment chosen" and "left" render
    /// differently, so they cannot share a key.
    func testAnUnsetFieldIsDistinctFromASetOne() {
        XCTAssertNotEqual(
            fingerprint(ReaderSettings(textAlign: nil)),
            fingerprint(ReaderSettings(textAlign: .start))
        )
        XCTAssertNotEqual(
            fingerprint(ReaderSettings(pageMargins: nil)),
            fingerprint(ReaderSettings(pageMargins: 0))
        )
    }

    /// The fingerprint is half of a cache key whose halves are joined by a newline, so it must
    /// not contain one or the two halves could be read apart in the wrong place.
    func testTheFingerprintContainsNoNewline() {
        let settings = ReaderSettings(
            theme: .custom,
            customBackgroundHex: "#000000",
            fontFamily: .openDyslexic,
            fontSize: 2.4,
            textAlign: .justify,
            lineHeight: .relaxed
        )

        XCTAssertFalse(fingerprint(settings).contains("\n"))
    }
}
