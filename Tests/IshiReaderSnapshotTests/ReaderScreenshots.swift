import XCTest
import SwiftUI
import ReadiumShared
@testable import IshiReader

/// The reader's own states, which are the ones a user on a self-hosted server actually meets
/// first: a book being fetched, and a book that could not be.
///
/// The page itself is deliberately absent. Readium renders into a web view, and this harness
/// gives a view 50ms on a run loop with no network — a captured page would be a picture of an
/// empty web view, which is exactly the kind of plausible-looking rubbish the harness was
/// rewritten to refuse. Checking the typeset page needs a device, and that is listed as such in
/// PORT_PLAN's verification section.
@MainActor
final class ReaderScreenshots: XCTestCase {

    private func capture(
        _ model: ReaderViewModel,
        named name: String,
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            ReaderContent(model: model, onClose: {})
                .appSettings(AppSettings()),
            named: name,
            devices: devices
        )
    }

    /// The chrome over the loading state, which is how the reader opens: the title bar is visible
    /// on arrival here, unlike on Android, because iOS has no back button to fall back on.
    func testOpeningABook() throws {
        try capture(
            .preview(isLoading: true),
            named: "Reader-1-Opening",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// A long title has to truncate beside the close button rather than push it off the edge.
    func testALongTitleInTheChrome() throws {
        try capture(
            .preview(
                book: Book(
                    title: "A Title Long Enough That It Cannot Possibly Fit Across A Phone's "
                        + "Title Bar Beside A Close Button",
                    author: "Sample Author 23",
                    cover: "",
                    url: "/read/manifest/long"
                ),
                isLoading: true
            ),
            named: "Reader-2-LongTitle",
            devices: [.phone, .phoneSmall]
        )
    }

    func testABookThatCouldNotBeFetched() throws {
        try capture(
            .preview(errorMessage: "Couldn't reach the server."),
            named: "Reader-3-Unreachable",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// The longest message any of these paths produces, so the two buttons under it are checked
    /// against text that wraps.
    func testABookThatCouldNotBeRead() throws {
        try capture(
            .preview(
                errorMessage: "This book's downloaded file couldn't be read. "
                    + "Try downloading it again."
            ),
            named: "Reader-4-Unreadable",
            devices: [.phone, .phoneSmall]
        )
    }

    /// Chrome hidden, which is every state after the first tap. Nothing of the app should be left
    /// on screen -- a bar that fades out but keeps its background would be visible here.
    func testChromeHidden() throws {
        try capture(
            .preview(errorMessage: "Couldn't reach the server.", isChromeVisible: false),
            named: "Reader-5-ChromeHidden"
        )
    }

    /// Book title and chapter stacked in one bar, with the contents button beside them. The risk
    /// is width: two lines of text, a close button and a list button on the smallest screen.
    func testTheChapterTitleInTheChrome() throws {
        try capture(
            .preview(
                isLoading: true,
                chapterTitle: "Part One: A Chapter Title Long Enough To Wrap",
                tableOfContents: ReaderViewModel.previewContents
            ),
            named: "Reader-6-ChapterTitle",
            devices: [.phone, .phoneSmall]
        )
    }

    /// The undo bar after a jump from the contents panel. It sits below the chrome and stays put
    /// until it is used or dismissed.
    func testTheReturnToPositionBar() throws {
        try capture(
            .preview(
                isLoading: true,
                chapterTitle: "2. A Complication",
                tableOfContents: ReaderViewModel.previewContents,
                showsReturn: true
            ),
            named: "Reader-7-ReturnBar",
            devices: [.phone, .phoneSmall]
        )
    }

    /// The bar outlives the chrome on purpose -- it has no timeout, so hiding it with the chrome
    /// would strand a reader who jumped and then tapped the page.
    func testTheReturnBarSurvivesTheChromeBeingHidden() throws {
        try capture(
            .preview(isLoading: true, isChromeVisible: false, showsReturn: true),
            named: "Reader-8-ReturnBarNoChrome"
        )
    }

    /// The contents panel itself: a flat list indented by depth, with a title long enough to wrap
    /// at the deepest indent a phone will show.
    func testTheContentsPanel() throws {
        try ScreenshotHarness.capture(
            ContentsPanel(entries: ReaderViewModel.previewContents, onSelect: { _ in })
                .appSettings(AppSettings()),
            named: "Reader-9-Contents",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// An EPUB with no nav document lists its resources instead of opening empty.
    func testTheContentsPanelFallsBackToTheReadingOrder() throws {
        let entries = TOCEntry.fromReadingOrder(
            (1 ... 12).map { Link(href: "OEBPS/chapter-\($0).xhtml") }
        )

        try ScreenshotHarness.capture(
            ContentsPanel(entries: entries, onSelect: { _ in })
                .appSettings(AppSettings()),
            named: "Reader-10-ContentsFallback",
            devices: [.phone]
        )
    }

    // MARK: - Settings

    /// The settings sheet as it opens: nothing chosen, so the theme grid has no selection and the
    /// footer says the book's own colours are in use.
    ///
    /// Captured through a binding over local state rather than through the view model, because
    /// the sheet is the whole subject here and a model would only add a navigator that cannot be
    /// drawn. The eight swatches each render in their own palette, which is the one thing in this
    /// screen that can only be checked by looking.
    func testTheSettingsSheet() throws {
        try captureSettings(
            ReaderSettings(),
            named: "Reader-11-Settings",
            devices: ScreenshotHarness.Device.allCases
        )
    }

    /// A theme picked and the typography moved off the publisher's: the selected swatch has to be
    /// unmistakable against seven others, and Reset becomes available.
    func testTheSettingsSheetWithAThemeChosen() throws {
        try captureSettings(
            ReaderSettings(
                theme: .contrast2,
                fontFamily: .openDyslexic,
                fontSize: 1.6,
                textAlign: .justify,
                lineHeight: .relaxed,
                pageMargins: 2.1
            ),
            named: "Reader-12-SettingsChosen",
            isModified: true,
            devices: [.phone, .phoneSmall]
        )
    }

    /// Custom adds two colour rows below the grid, and its own swatch previews the pair -- so a
    /// reader can see what they picked without reopening the picker.
    func testTheSettingsSheetWithACustomTheme() throws {
        try captureSettings(
            ReaderSettings(
                theme: .custom,
                customBackgroundHex: "#1E1B2E",
                customTextHex: "#E8E4F0"
            ),
            named: "Reader-13-SettingsCustom",
            isModified: true,
            devices: [.phone]
        )
    }

    /// Scrolled layout, which disables the Columns row -- Readium ignores a column count while
    /// scrolling, so the row has to look unavailable rather than merely do nothing.
    func testTheSettingsSheetWhileScrolling() throws {
        try captureSettings(
            ReaderSettings(publisherStyles: true, layout: .scrolled, verticalMargin: 28),
            named: "Reader-14-SettingsScrolled",
            isModified: true,
            devices: [.phone]
        )
    }

    private func captureSettings(
        _ settings: ReaderSettings,
        named name: String,
        isModified: Bool = false,
        devices: [ScreenshotHarness.Device] = [.phone]
    ) throws {
        try ScreenshotHarness.capture(
            SettingsSheetHost(settings: settings, isModified: isModified)
                .appSettings(AppSettings()),
            named: name,
            devices: devices
        )
    }
}

/// Holds the settings in `@State` so the sheet's bindings have somewhere to write.
///
/// A `Binding.constant` would render identically, and then quietly stop rendering the day a row
/// reads its own binding back during layout -- a segmented picker does exactly that.
private struct SettingsSheetHost: View {

    @State private var settings: ReaderSettings
    private let isModified: Bool

    init(settings: ReaderSettings, isModified: Bool) {
        _settings = State(initialValue: settings)
        self.isModified = isModified
    }

    var body: some View {
        ReaderSettingsSheet(settings: $settings, isModified: isModified, onReset: {}, onRecalculate: {})
    }
}
