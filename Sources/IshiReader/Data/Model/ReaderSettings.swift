import Foundation
import ReadiumNavigator

/// The first seven entries match the website's theme palette (`src/preferences/models/theme.ts`)
/// exactly, hex for hex, and so match the Android build's `ReaderTheme` too. `custom` is a
/// user-picked pair with no website counterpart.
///
/// The hexes are the setting; Readium's own `Theme` enum is a separate axis handled by
/// ``ReaderSettings/appearance`` -- see the long note there for why this port sets it where the
/// website and Android deliberately do not.
public enum ReaderTheme: String, Codable, CaseIterable, Sendable {
    case light
    case dark
    case sepia
    case paper
    case contrast1
    case contrast2
    case contrast3
    /// Rendered through ``ReaderSettings/customBackgroundHex`` and
    /// ``ReaderSettings/customTextHex``; this entry's own hexes are only the placeholder shown
    /// before the reader has picked anything.
    case custom

    public var backgroundHex: String {
        switch self {
        case .light: return "#FFFFFF"
        case .dark: return "#000000"
        case .sepia: return "#e9ddc8"
        case .paper: return "#faf4e8"
        case .contrast1: return "#000000"
        case .contrast2: return "#181842"
        case .contrast3: return "#c5e7cd"
        case .custom: return "#FFFFFF"
        }
    }

    public var textHex: String {
        switch self {
        case .light: return "#121212"
        case .dark: return "#FEFEFE"
        case .sepia: return "#000000"
        case .paper: return "#121212"
        case .contrast1: return "#ffff00"
        case .contrast2: return "#ffffff"
        case .contrast3: return "#000000"
        case .custom: return "#121212"
        }
    }

    public var label: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .sepia: return "Sepia"
        case .paper: return "Paper"
        case .contrast1: return "Contrast 1"
        case .contrast2: return "Contrast 2"
        case .contrast3: return "Contrast 3"
        case .custom: return "Custom"
        }
    }
}

/// The four typefaces the Android build offers, and the four that work here without shipping a
/// font.
///
/// `serif`/`sansSerif`/`monospace` are CSS generic families. `openDyslexic` is the one embedded
/// face that is wired up for free: `EPUBNavigatorViewModel.init` appends a
/// `CSSFontFamilyDeclaration` for its four `.otf` faces out of the navigator's own bundle, so
/// naming it is enough.
///
/// `FontFamily.accessibleDfA` and `.iaWriterDuospace` are deliberately *not* offered even though
/// they exist as constants and their files ship in the toolkit's `readium-css/fonts` directory.
/// Nothing declares them -- no `@font-face` anywhere in the navigator's assets, and no default
/// declaration beside OpenDyslexic's -- so picking one would silently fall back to the
/// publisher's font. They would need declaring against files inside Readium's own
/// `Bundle.module`, which this app has no supported way to reach.
public enum ReaderFontFamily: String, Codable, CaseIterable, Sendable {
    case serif
    case sansSerif
    case monospace
    case openDyslexic

    public var label: String {
        switch self {
        case .serif: return "Serif"
        case .sansSerif: return "Sans"
        case .monospace: return "Mono"
        case .openDyslexic: return "Dyslexic"
        }
    }

    var readium: FontFamily {
        switch self {
        case .serif: return .serif
        case .sansSerif: return .sansSerif
        case .monospace: return .monospace
        case .openDyslexic: return .openDyslexic
        }
    }
}

/// Only the two alignments that make sense for running text.
///
/// Readium's `TextAlignment` also has `center`, `end`, `left` and `right`; none belongs on a
/// whole book, and the Android build and the website both offer exactly these two.
public enum ReaderTextAlign: String, Codable, CaseIterable, Sendable {
    case start
    case justify

    public var label: String {
        switch self {
        case .start: return "Left"
        case .justify: return "Justify"
        }
    }

    var readium: TextAlignment {
        switch self {
        case .start: return .start
        case .justify: return .justify
        }
    }
}

/// Three named steps rather than a slider, matching both the Android build (`1.35`/`1.5`/`1.75`)
/// and the website, which also presents this as `small`/`medium`/`large` instead of a number.
///
/// All three sit inside the `1.0 ... 2.0` range Readium's own preferences editor declares for
/// `lineHeight`.
public enum ReaderLineHeight: String, Codable, CaseIterable, Sendable {
    case compact
    case normal
    case relaxed

    public var value: Double {
        switch self {
        case .compact: return 1.35
        case .normal: return 1.5
        case .relaxed: return 1.75
        }
    }

    public var label: String {
        switch self {
        case .compact: return "Compact"
        case .normal: return "Normal"
        case .relaxed: return "Relaxed"
        }
    }
}

public enum ReaderLayout: String, Codable, CaseIterable, Sendable {
    case paginated
    case scrolled

    public var label: String {
        switch self {
        case .paginated: return "Paged"
        case .scrolled: return "Scrolled"
        }
    }
}

/// How many reflowable columns a page is split into.
///
/// **Not ported from Android -- restored from the website.** `ReaderSettings.kt` leaves column
/// count out and says why: the Kotlin toolkit's `ColumnCount` enum has only `AUTO` in that
/// version, so there was nothing to choose from. Swift's has `auto`, `one` and `two`, and the
/// website has had a three-way `columnCount` setting all along
/// (`usePreferencesConfig.ts` maps `"auto"` to null and otherwise to the number). So this is the
/// web behaviour arriving on a second client, not a new idea -- and two columns is the difference
/// between an iPad in landscape reading like a book and reading like a very wide phone.
public enum ReaderColumnCount: String, Codable, CaseIterable, Sendable {
    case auto
    case one
    case two

    public var label: String {
        switch self {
        case .auto: return "Auto"
        case .one: return "1"
        case .two: return "2"
        }
    }

    var readium: ColumnCount {
        switch self {
        case .auto: return .auto
        case .one: return .one
        case .two: return .two
        }
    }
}

/// Which of the footer's facts to show, and in which pre-arranged combination.
///
/// Every case but ``custom`` renders as a single string, placed by
/// ``PositionDisplayAlignment``. ``custom`` instead places each fact independently through
/// ``ReaderSettings/positionPercentSlot``, ``ReaderSettings/positionBookPageSlot`` and
/// ``ReaderSettings/positionChapterPageSlot``, so the book page can sit centred while the
/// chapter page sits hard right.
///
/// Persisted by name inside the settings blob, so new cases must be *appended*: reordering is
/// harmless, renaming silently resets the setting to ``off``.
///
/// Android spells the first case `NONE`. Here it is ``off``, because a Swift enum case named
/// `none` shadows `Optional.none`: the day anything holds a `PositionDisplayMode?`, `.none`
/// becomes ambiguous and resolves to the empty optional instead of this case. The label the
/// reader sees was always "Off" anyway.
public enum PositionDisplayMode: String, Codable, CaseIterable, Sendable {
    case off
    case page
    case percent
    case pagePercent
    case chapterPagePercent
    case custom

    public var label: String {
        switch self {
        case .off: return "Off"
        case .page: return "Page"
        case .percent: return "Percent"
        case .pagePercent: return "Page + Percent"
        case .chapterPagePercent: return "Chapter Page + Percent"
        case .custom: return "Custom"
        }
    }

    /// An example of what this mode actually puts on screen, for the picker.
    ///
    /// The modes' names describe their *inputs*; two of them ("Page + Percent", "Chapter Page +
    /// Percent") differ only in which page number they count, which no label short enough to fit
    /// a row conveys. A sample does it immediately.
    public var sample: String? {
        switch self {
        case .off: return nil
        case .page: return "206 of 272"
        case .percent: return "67.3%"
        case .pagePercent: return "206 of 272 (75.7%)"
        case .chapterPagePercent: return "4 of 12 (75.7%)"
        case .custom: return nil
        }
    }

    /// Whether this mode shows a page number at all, and so whether it has anything to wait for
    /// while the sweep runs. ``percent`` does not: it is derived from the locator alone.
    var needsPageCount: Bool {
        switch self {
        case .off, .percent: return false
        case .page, .pagePercent, .chapterPagePercent: return true
        // Depends on which slots are on; see ``ReaderPositionDisplay/isPageCountLoading``.
        case .custom: return true
        }
    }
}

/// Where ``PositionDisplayMode``'s single string sits in the footer.
///
/// Spelled left/centre/right rather than SwiftUI's leading/centre/trailing because that is what
/// the setting means to the reader: a footer the reader has pinned left should stay left. The
/// labels and the layout agree in this app, which ships one language.
public enum PositionDisplayAlignment: String, Codable, CaseIterable, Sendable {
    case left
    case center
    case right

    public var label: String {
        switch self {
        case .left: return "Left"
        case .center: return "Center"
        case .right: return "Right"
        }
    }
}

/// Where one fact sits under ``PositionDisplayMode/custom`` -- the per-fact counterpart to
/// ``PositionDisplayAlignment``, plus an "off" state so each fact can be hidden on its own
/// rather than only in the combinations the other modes offer.
///
/// Several facts may share a slot; ``ReaderPositionDisplay/slotTexts(settings:locator:totalPositions:pageCount:suppressPageCounts:)``
/// decides how they are joined.
public enum PositionSlot: String, Codable, CaseIterable, Sendable {
    case off
    case left
    case center
    case right

    public var label: String {
        switch self {
        case .off: return "Off"
        case .left: return "Left"
        case .center: return "Center"
        case .right: return "Right"
        }
    }
}

/// In-book reading preferences: how a book's text is rendered, as opposed to `AppSettings`, which
/// is the app's own chrome.
///
/// A port of Android's `ReaderSettings`, minus the parts that belong to other phases or to
/// Android alone:
///
/// - **Comics** (`comicReadingDirection`, `comicSpreadOffset`, `mangaPreloadPages`) are Phase 7.
///   Readium Swift has counterparts for all three (`readingProgression`, `offsetFirstPage`, and
///   the navigator's `preloadPreviousPositionCount`/`preloadNextPositionCount`), so they will
///   port; they are just not settings an EPUB reader has any use for. The Android store keeps two
///   separate persisted objects for exactly this reason, which is why
///   ``ReaderPreferencesStore`` already has a comic key it does not yet write to.
/// - **`volumeButtonsPageTurn`** has no iOS counterpart. Android reads it in
///   `dispatchKeyEvent`; iOS gives an app no hardware volume key events at all. The nearest
///   thing is watching `AVAudioSession.outputVolume` change and clamping it back, which fights
///   the system volume HUD and breaks under audio routing -- not worth it for a sideloaded app.
/// - **`dictionaryAppComponent`** is an Android `ComponentName` for an `ACTION_PROCESS_TEXT`
///   intent. iOS's equivalent is the system Look Up action, which Readium already puts in the
///   selection menu through `EditingAction.lookup`; there is nothing to configure. Phase 4 owns
///   the selection menu.
///
/// Every nullable field keeps Android's meaning: nil is "use the publication's own styling",
/// spelled per-field because there is no one enum value that means it across all of them.
public struct ReaderSettings: Codable, Equatable, Sendable {

    public var theme: ReaderTheme?
    /// Only read when ``theme`` is `.custom`. `"#RRGGBB"`, the same convention as
    /// `AppSettings.accentColor`.
    public var customBackgroundHex: String?
    public var customTextHex: String?

    public var fontFamily: ReaderFontFamily?
    public var fontSize: Double
    public var textAlign: ReaderTextAlign?
    public var lineHeight: ReaderLineHeight?
    public var paragraphSpacing: Double?
    public var paragraphIndent: Double?
    public var wordSpacing: Double?
    public var letterSpacing: Double?
    public var hyphens: Bool?

    /// Off by default, where Readium's own resolver defaults it *on*.
    ///
    /// Deliberate, and the same choice Android made. Readium gates `letterSpacing`,
    /// `wordSpacing`, `lineHeight`, `paragraphSpacing`, `paragraphIndent`, `textAlign`, `hyphens`
    /// and `typeScale` on `!publisherStyles` -- every typography control in this struct bar font
    /// size and family. Defaulting it on would mean a sheet where most rows move a slider and
    /// change nothing.
    public var publisherStyles: Bool

    public var layout: ReaderLayout
    public var columnCount: ReaderColumnCount

    /// Readium's `pageMargins`: a factor applied to the horizontal margins, not a length.
    ///
    /// Android's own comment says the exact bounds "could not be confirmed" and settles on
    /// 0.5-4.0 by inference from a docs example. Swift's `EPUBPreferencesEditor` states them
    /// outright -- `supportedRange: 0.0 ... 4.0`, `progressionStrategy: .increment(0.3)`,
    /// default 1.0 -- so this side uses the declared range instead of an inferred one.
    public var pageMargins: Double?

    /// Vertical breathing room above and below the text, in points.
    ///
    /// Android applies this as plain `View` padding around the navigator's container, because its
    /// comment is right that `pageMargins` is horizontal-only and the Kotlin toolkit has no
    /// vertical equivalent. The Swift toolkit *does* have one -- `Configuration.contentInset` --
    /// so this stays inside Readium here, where the text reflows into the smaller box instead of
    /// being clipped by a padded container.
    ///
    /// It is the one setting that cannot be submitted live. `contentInset` is read when a spread
    /// loads, not when preferences are applied: `submitPreferences` only repaints the background
    /// and toggles pagination scrolling, and the spread views' own `applySettings()` is what
    /// calls `updateContentInset()`. So changing this rebuilds the navigator around the
    /// already-parsed publication -- see `ReaderViewModel.apply(_:previous:)`.
    public var verticalMargin: Double

    /// The current chapter's title, over the top of the page.
    ///
    /// App-level chrome computed from the live locator and the table of contents, not a Readium
    /// preference -- same as the footer below.
    public var showChapterTitle: Bool

    /// What the footer shows, if anything.
    public var positionDisplayMode: PositionDisplayMode
    /// Where ``positionDisplayMode``'s string sits. Ignored by ``PositionDisplayMode/custom``,
    /// which places each fact itself.
    public var positionDisplayAlignment: PositionDisplayAlignment

    /// Where the book-wide percent sits under ``PositionDisplayMode/custom``; ignored by every
    /// other mode.
    ///
    /// The defaults put the percent beside the book page in the centre and the chapter page out
    /// to the right -- the arrangement `custom` exists for -- so picking the mode is useful
    /// before touching any of the three slots.
    public var positionPercentSlot: PositionSlot
    /// Where the book-wide page ("206 of 272") sits under ``PositionDisplayMode/custom``.
    public var positionBookPageSlot: PositionSlot
    /// Where the within-chapter page ("4/12") sits under ``PositionDisplayMode/custom``.
    public var positionChapterPageSlot: PositionSlot
    /// How two facts sharing a slot are joined: on, with a middot ("206 of 272 · 67.3%"); off,
    /// with the percent in parentheses the way ``PositionDisplayMode/pagePercent`` has always
    /// shown it ("206 of 272 (67.3%)"). Only consulted when a slot actually holds more than one
    /// fact.
    public var positionSlotsUseMiddot: Bool

    public init(
        theme: ReaderTheme? = nil,
        customBackgroundHex: String? = nil,
        customTextHex: String? = nil,
        fontFamily: ReaderFontFamily? = nil,
        fontSize: Double = 1.0,
        textAlign: ReaderTextAlign? = nil,
        lineHeight: ReaderLineHeight? = nil,
        paragraphSpacing: Double? = nil,
        paragraphIndent: Double? = nil,
        wordSpacing: Double? = nil,
        letterSpacing: Double? = nil,
        hyphens: Bool? = nil,
        publisherStyles: Bool = false,
        layout: ReaderLayout = .paginated,
        columnCount: ReaderColumnCount = .auto,
        pageMargins: Double? = nil,
        verticalMargin: Double = 0,
        showChapterTitle: Bool = false,
        positionDisplayMode: PositionDisplayMode = .off,
        positionDisplayAlignment: PositionDisplayAlignment = .center,
        positionPercentSlot: PositionSlot = .center,
        positionBookPageSlot: PositionSlot = .center,
        positionChapterPageSlot: PositionSlot = .right,
        positionSlotsUseMiddot: Bool = false
    ) {
        self.theme = theme
        self.customBackgroundHex = customBackgroundHex
        self.customTextHex = customTextHex
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.textAlign = textAlign
        self.lineHeight = lineHeight
        self.paragraphSpacing = paragraphSpacing
        self.paragraphIndent = paragraphIndent
        self.wordSpacing = wordSpacing
        self.letterSpacing = letterSpacing
        self.hyphens = hyphens
        self.publisherStyles = publisherStyles
        self.layout = layout
        self.columnCount = columnCount
        self.pageMargins = pageMargins
        self.verticalMargin = verticalMargin
        self.showChapterTitle = showChapterTitle
        self.positionDisplayMode = positionDisplayMode
        self.positionDisplayAlignment = positionDisplayAlignment
        self.positionPercentSlot = positionPercentSlot
        self.positionBookPageSlot = positionBookPageSlot
        self.positionChapterPageSlot = positionChapterPageSlot
        self.positionSlotsUseMiddot = positionSlotsUseMiddot
    }

    /// Decoding survives a blob written by a build with fewer fields, more fields, *or* a value
    /// this build cannot read.
    ///
    /// Android gets the first two from `Json { ignoreUnknownKeys = true }` plus Kotlin default
    /// arguments. Swift's synthesised `init(from:)` would throw on a missing key for the
    /// non-optional fields, which would discard the reader's whole settings blob the first time
    /// this struct grew a field.
    ///
    /// The third is the one that bit. `decodeIfPresent` tolerates a key that is absent but still
    /// throws on a key that is present and unreadable -- and because this is one JSON blob rather
    /// than a row of columns, a single bad field throws away *every* setting the reader has. That
    /// is a live scenario for a sideloaded app: a newer build writes an enum case this one does
    /// not have, SideStore refreshes to an older IPA, and the reader loses their theme, their
    /// font and their margins because of one word. So every field is read with `try?` and falls
    /// back to its own default, which degrades one setting instead of all of them.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        func value<T: Decodable>(_ key: CodingKeys, as type: T.Type) -> T? {
            try? container.decodeIfPresent(type, forKey: key)
        }

        self.init(
            theme: value(.theme, as: ReaderTheme.self),
            customBackgroundHex: value(.customBackgroundHex, as: String.self),
            customTextHex: value(.customTextHex, as: String.self),
            fontFamily: value(.fontFamily, as: ReaderFontFamily.self),
            fontSize: value(.fontSize, as: Double.self) ?? 1.0,
            textAlign: value(.textAlign, as: ReaderTextAlign.self),
            lineHeight: value(.lineHeight, as: ReaderLineHeight.self),
            paragraphSpacing: value(.paragraphSpacing, as: Double.self),
            paragraphIndent: value(.paragraphIndent, as: Double.self),
            wordSpacing: value(.wordSpacing, as: Double.self),
            letterSpacing: value(.letterSpacing, as: Double.self),
            hyphens: value(.hyphens, as: Bool.self),
            publisherStyles: value(.publisherStyles, as: Bool.self) ?? false,
            layout: value(.layout, as: ReaderLayout.self) ?? .paginated,
            columnCount: value(.columnCount, as: ReaderColumnCount.self) ?? .auto,
            pageMargins: value(.pageMargins, as: Double.self),
            verticalMargin: value(.verticalMargin, as: Double.self) ?? 0,
            showChapterTitle: value(.showChapterTitle, as: Bool.self) ?? false,
            positionDisplayMode: value(.positionDisplayMode, as: PositionDisplayMode.self) ?? .off,
            positionDisplayAlignment: value(.positionDisplayAlignment, as: PositionDisplayAlignment.self) ?? .center,
            positionPercentSlot: value(.positionPercentSlot, as: PositionSlot.self) ?? .center,
            positionBookPageSlot: value(.positionBookPageSlot, as: PositionSlot.self) ?? .center,
            positionChapterPageSlot: value(.positionChapterPageSlot, as: PositionSlot.self) ?? .right,
            positionSlotsUseMiddot: value(.positionSlotsUseMiddot, as: Bool.self) ?? false
        )
    }
}

// MARK: - Resolving

public extension ReaderSettings {

    /// The background actually rendered, routing `.custom` through ``customBackgroundHex``.
    /// Nil means "no override" -- the publication's own styling, which is what a nil ``theme``
    /// has always meant.
    var effectiveBackgroundHex: String? {
        switch theme {
        case nil: return nil
        case .custom: return customBackgroundHex ?? ReaderTheme.custom.backgroundHex
        case let theme?: return theme.backgroundHex
        }
    }

    /// Text-colour counterpart to ``effectiveBackgroundHex``.
    var effectiveTextHex: String? {
        switch theme {
        case nil: return nil
        case .custom: return customTextHex ?? ReaderTheme.custom.textHex
        case let theme?: return theme.textHex
        }
    }

    /// Which of readium-css's preset appearances to put underneath the chosen colours.
    ///
    /// **This is the one place this port deliberately does more than the website and Android do.**
    /// Both of those drive every theme purely through `backgroundColor`/`textColor` overrides and
    /// never set `theme` at all. That is nearly enough, and it is worth being exact about what it
    /// misses, because it is a legibility bug rather than a matter of taste.
    ///
    /// Setting `--USER__textColor` makes readium-css emit:
    ///
    /// ```css
    /// :root[style*="--USER__textColor"] *:not(h1):not(h2):not(h3):not(h4):not(h5):not(h6):not(pre) {
    ///   color: inherit !important;
    /// }
    /// ```
    ///
    /// Headings and `<pre>` are excluded, so a book whose own stylesheet sets
    /// `h2 { color: #333 }` keeps that colour -- a near-invisible heading on a black page. `a` is
    /// *not* excluded, so links lose their colour and become indistinguishable from body text.
    /// Night mode's rule is `*:not(a) { color: inherit !important }` plus explicit
    /// `a:link`/`a:visited` colours, which fixes both. The user's own hexes still win either way:
    /// they land on `--USER__*`, and the appearance presets only set the `--RS__*` fallbacks.
    ///
    /// Which side to pick is decided by the background's luminance, using the same formula and
    /// the same 0.5 crossover as `Color.isLight` -- the app's existing answer to this exact
    /// question, kept in one place so a custom colour cannot be called light here and dark there.
    ///
    /// `.sepia` is never returned, even for ``ReaderTheme/sepia`` and ``ReaderTheme/paper``
    /// (whose hexes are in fact readium-css's own sepia preset, `#faf4e8` on `#121212`). Sepia
    /// mode puts `mix-blend-mode: multiply` on every `img` and `svg`, which tints a book's
    /// illustrations. That is a change in how the book *looks*, not a fix for anything, and
    /// neither of the other two clients does it.
    var appearance: Theme? {
        guard
            let background = effectiveBackgroundHex,
            let luminance = ReaderSettings.luminance(ofHex: background)
        else {
            // No colours chosen, or a hex that cannot be read: leave the appearance unset rather
            // than guess at one, which is also what the other two clients always do.
            return nil
        }
        return luminance > 0.5 ? .light : .dark
    }

    /// The luminance ``appearance`` thresholds on.
    ///
    /// Deliberately the same arithmetic as `Color.isLight`: the WCAG coefficients applied to the
    /// raw sRGB channels, without linearising them first. Linearising would be more correct in the
    /// abstract and would move the crossover, which is the problem -- two helpers in one app
    /// disagreeing about whether a colour is light is worse than both being approximate in the
    /// same direction. Nil for a hex that cannot be parsed.
    static func luminance(ofHex hex: String) -> Double? {
        guard let color = ReadiumNavigator.Color(hex: hex) else { return nil }
        let red = Double((color.rawValue >> 16) & 0xFF) / 255
        let green = Double((color.rawValue >> 8) & 0xFF) / 255
        let blue = Double(color.rawValue & 0xFF) / 255
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// What gets submitted to the navigator.
    ///
    /// `readingProgression` and `spread` are left unset on purpose: an EPUB's own metadata
    /// decides its direction, and spreads are a fixed-layout concern. Phase 7 sets both for
    /// comics, at the navigator factory rather than here -- see Android's note about
    /// `EpubPreferences` rejecting a submitted `Spread.AUTO`.
    func toEPUBPreferences() -> EPUBPreferences {
        EPUBPreferences(
            backgroundColor: effectiveBackgroundHex.flatMap { ReadiumNavigator.Color(hex: $0) },
            columnCount: columnCount.readium,
            fontFamily: fontFamily?.readium,
            fontSize: fontSize,
            hyphens: hyphens,
            letterSpacing: letterSpacing,
            lineHeight: lineHeight?.value,
            pageMargins: pageMargins,
            paragraphIndent: paragraphIndent,
            paragraphSpacing: paragraphSpacing,
            publisherStyles: publisherStyles,
            scroll: layout == .scrolled,
            textAlign: textAlign?.readium,
            textColor: effectiveTextHex.flatMap { ReadiumNavigator.Color(hex: $0) },
            theme: appearance,
            wordSpacing: wordSpacing
        )
    }
}

// MARK: - Layout fingerprint

public extension ReaderSettings {

    /// Everything that can change where a page break falls, as one string.
    ///
    /// The cache key for a full-book page-count sweep: the same book at the same fingerprint has
    /// the same page count, so a sweep is done once per book per layout per device and replayed
    /// instantly after that.
    ///
    /// `width` and `height` are the navigator's laid-out content area in points. They are as much
    /// a layout input as any user setting -- they feed Readium's own column heuristic -- even
    /// though the reader never sets them directly, which is why rotating the device or opening a
    /// Split View invalidates the sweep rather than silently reusing a portrait one.
    ///
    /// **``theme`` is deliberately absent.** Colours do not reflow text, so re-sweeping a
    /// 500-resource book because the reader switched to Sepia would be minutes of work for an
    /// identical answer.
    ///
    /// **So is everything about the footer** -- ``positionDisplayMode`` and the slots. They
    /// decide how a page number is *displayed*; nothing about them moves a word on the page.
    /// Including one would throw away a finished sweep because the reader nudged the footer from
    /// centre to right, which is the most expensive possible response to a cosmetic choice.
    ///
    /// **``columnCount`` is deliberately present, where Android's fingerprint has no such
    /// field.** It could not: its toolkit offered only `AUTO`. Here one column and two are a
    /// factor-of-two difference in the page count, so leaving it out would serve a two-column
    /// sweep to a one-column reader.
    ///
    /// Every number is formatted to a fixed number of decimals rather than interpolated. A
    /// `Double`'s default description is shortest-round-trip, so two values a slider step apart
    /// can print to different lengths and -- worse -- an arithmetic result that is visually 1.5
    /// can print as `1.5000000000000002` and miss its own cache entry.
    func layoutFingerprint(width: Double, height: Double) -> String {
        [
            fontFamily?.rawValue ?? "-",
            Self.number(fontSize),
            textAlign?.rawValue ?? "-",
            lineHeight?.rawValue ?? "-",
            Self.number(paragraphSpacing),
            Self.number(paragraphIndent),
            Self.number(wordSpacing),
            Self.number(letterSpacing),
            hyphens.map { $0 ? "y" : "n" } ?? "-",
            publisherStyles ? "y" : "n",
            layout.rawValue,
            columnCount.rawValue,
            Self.number(pageMargins),
            Self.number(verticalMargin),
            Self.number(width),
            Self.number(height),
        ].joined(separator: "|")
    }

    private static func number(_ value: Double?) -> String {
        guard let value else { return "-" }
        return String(format: "%.3f", value)
    }
}

// MARK: - Ranges

/// The bounds the settings sheet moves within, taken from `EPUBPreferencesEditor`'s own
/// `supportedRange` and `progressionStrategy` declarations rather than chosen here.
///
/// Worth stating because Android's sheet does not match them everywhere: its paragraph-spacing
/// slider runs to 3.0 where Readium declares `0.0 ... 2.0`. Nothing clamps a submitted value --
/// the range lives in the editor, not in the settings resolver -- so Android's extra headroom
/// does reach the CSS and is not broken, merely outside what Readium's own UI would offer. This
/// side stays inside the declared range.
public enum ReaderSettingRange {
    /// Readium declares `0.1 ... 5.0`. Narrowed at the bottom only: 10% of the base size is not a
    /// readable page, and Android's sheet starts at 0.7 for the same reason.
    public static let fontSize: ClosedRange<Double> = 0.7 ... 4.0
    public static let fontSizeStep = 0.1

    public static let pageMargins: ClosedRange<Double> = 0.0 ... 4.0
    public static let pageMarginsStep = 0.3

    public static let paragraphSpacing: ClosedRange<Double> = 0.0 ... 2.0
    public static let paragraphSpacingStep = 0.1

    public static let paragraphIndent: ClosedRange<Double> = 0.0 ... 3.0
    public static let paragraphIndentStep = 0.2

    public static let wordSpacing: ClosedRange<Double> = 0.0 ... 1.0
    public static let wordSpacingStep = 0.1

    public static let letterSpacing: ClosedRange<Double> = 0.0 ... 1.0
    public static let letterSpacingStep = 0.1

    /// Points, and this one is ours: it is applied as a content inset, not a Readium preference,
    /// so there is no declared range to defer to. Android's slider is 0-64dp; same here.
    public static let verticalMargin: ClosedRange<Double> = 0.0 ... 64.0
    public static let verticalMarginStep = 4.0
}
