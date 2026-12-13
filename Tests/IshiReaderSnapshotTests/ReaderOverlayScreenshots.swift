import XCTest
import SwiftUI
@testable import IshiReader

/// The two overlays that sit against the page, and the settings rows that arrange them.
///
/// Captured as galleries rather than one picture per configuration. These bars are a few words of
/// text on a coloured strip, and the thing that goes wrong with them is not any one of them in
/// isolation -- it is two of them being indistinguishable, or a fact landing somewhere other than
/// the edge it was assigned. That only shows up side by side.
@MainActor
final class ReaderOverlayScreenshots: XCTestCase {

    /// Every mode the footer can render, over the default white page.
    func testThePositionBarInEveryMode() throws {
        try ScreenshotHarness.capture(
            PositionBarGallery(settings: ReaderSettings())
                .appSettings(AppSettings()),
            named: "Reader-15-PositionBars",
            devices: [.phone]
        )
    }

    /// The same bars against the harshest theme the app offers: yellow on black, where a bar
    /// drawn in the app's chrome colours instead of the page's would be unmissable.
    func testThePositionBarOnADarkTheme() throws {
        try ScreenshotHarness.capture(
            PositionBarGallery(settings: ReaderSettings(theme: .contrast1))
                .appSettings(AppSettings()),
            named: "Reader-16-PositionBarsDark",
            devices: [.phone]
        )
    }

    /// The Display rows as they open: the chapter-title switch and the mode menu, with the
    /// alignment row that every preset mode shares.
    func testTheDisplaySettings() throws {
        try captureDisplay(
            ReaderSettings(positionDisplayMode: .pagePercent),
            named: "Reader-17-SettingsDisplay"
        )
    }

    /// Custom mode, which replaces the single alignment row with one slot row per fact plus the
    /// middot switch -- four rows that appear and disappear together.
    func testTheDisplaySettingsInCustomMode() throws {
        try captureDisplay(
            ReaderSettings(
                showChapterTitle: true,
                positionDisplayMode: .custom,
                positionPercentSlot: .left,
                positionBookPageSlot: .center,
                positionChapterPageSlot: .right,
                positionSlotsUseMiddot: true
            ),
            named: "Reader-18-SettingsDisplayCustom"
        )
    }

    /// Off, which hides the alignment row: there is nothing to align.
    func testTheDisplaySettingsWithTheFooterOff() throws {
        try captureDisplay(ReaderSettings(), named: "Reader-19-SettingsDisplayOff")
    }

    private func captureDisplay(
        _ settings: ReaderSettings,
        named name: String
    ) throws {
        try ScreenshotHarness.capture(
            DisplaySectionHost(settings: settings)
                .appSettings(AppSettings()),
            named: name,
            devices: [.phone]
        )
    }
}

/// Holds the settings in `@State` so the rows' bindings have somewhere to write -- a
/// `Binding.constant` stops rendering the moment a row reads its binding back during layout,
/// which a segmented picker does.
private struct DisplaySectionHost: View {

    @State private var settings: ReaderSettings

    init(settings: ReaderSettings) {
        _settings = State(initialValue: settings)
    }

    var body: some View {
        NavigationStack {
            Form {
                ReaderDisplaySettings(settings: $settings)
            }
            .navigationTitle("Reading")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Every footer configuration at once, over a mock page.
private struct PositionBarGallery: View {

    let settings: ReaderSettings

    private var colors: ReaderPageColors { ReaderPageColors(settings: settings) }

    var body: some View {
        ZStack {
            colors.background.ignoresSafeArea()

            VStack(spacing: 14) {
                ReaderChapterTitleBar(
                    title: "Chapter Seven: The Weight of Small Decisions",
                    colors: colors
                )

                bar("Page, left", text: "206 of 272", alignment: .left)
                bar("Page, centre", text: "206 of 272", alignment: .center)
                bar("Page + percent, right", text: "206 of 272 (75.7%)", alignment: .right)
                bar("Chapter page + percent", text: "4 of 12 (67.3%)", alignment: .center)

                // The one that is worth looking at: three facts, three edges. The centred one has
                // to sit on true screen centre rather than in the middle of what is left over
                // between the other two, which differ in width.
                labelled("Custom slots") {
                    ReaderPositionBar(
                        text: nil,
                        slots: PositionSlotTexts(
                            left: "75.7%",
                            center: "206 of 272",
                            right: "4/12"
                        ),
                        alignment: .center,
                        isLoading: false,
                        loadingProgress: nil,
                        colors: colors
                    )
                }

                // Mid-sweep: the page facts are blank, the percent is not, and the ring sits
                // beside whatever the centre cell still holds.
                labelled("Counting, 62%") {
                    ReaderPositionBar(
                        text: nil,
                        slots: PositionSlotTexts(center: "48.0%"),
                        alignment: .center,
                        isLoading: true,
                        loadingProgress: 0.62,
                        colors: colors
                    )
                }

                labelled("Counting, start unknown") {
                    ReaderPositionBar(
                        text: nil,
                        slots: nil,
                        alignment: .center,
                        isLoading: true,
                        loadingProgress: nil,
                        colors: colors
                    )
                }

                Spacer(minLength: 0)
            }
        }
    }

    private func bar(
        _ caption: String,
        text: String,
        alignment: PositionDisplayAlignment
    ) -> some View {
        labelled(caption) {
            ReaderPositionBar(
                text: text,
                slots: nil,
                alignment: alignment,
                isLoading: false,
                loadingProgress: nil,
                colors: colors
            )
        }
    }

    /// The caption is the harness's own annotation, not part of the bar -- it names which
    /// configuration each strip is, which a reviewer otherwise has to infer from the text.
    private func labelled<Content: View>(
        _ caption: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(caption)
                .font(.caption2)
                .foregroundStyle(colors.foreground.opacity(0.55))
                .padding(.horizontal, 32)
            content()
        }
    }
}
