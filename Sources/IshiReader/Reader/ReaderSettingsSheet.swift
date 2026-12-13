import SwiftUI

/// How a book's text is rendered, changed while reading it.
///
/// Edits apply immediately, with no Apply button and no local draft: `EPUBNavigatorViewController`
/// re-lays out the page in place and keeps the reader's position, so the sheet over the top is a
/// live preview of the page behind it. That is also why the sheet uses
/// `presentationDetents(.medium, .large)` -- at the medium detent there is still a page visible to
/// watch change, which is the whole reason to put these controls in front of a book instead of in
/// the app's own settings drawer.
///
/// Ports `ReaderSettingsSheet.kt`'s structure, section for section. What is not here: Reading
/// Direction and the two manga rows (Phase 7), and the volume-keys toggle, which has no iOS
/// counterpart at all -- see ``ReaderSettings``.
struct ReaderSettingsSheet: View {

    @Binding var settings: ReaderSettings
    /// Whether anything has been changed from the defaults, so Reset can be offered only when it
    /// would do something.
    let isModified: Bool
    let onReset: () -> Void
    /// Throws this book's cached page counts away and measures it again.
    let onRecalculate: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                themeSection
                textSection
                layoutSection
                spacingSection
                recalculateSection
                ReaderDisplaySettings(settings: $settings)
            }
            .navigationTitle("Reading")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset", action: onReset)
                        .disabled(!isModified)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Theme

    private var themeSection: some View {
        Section {
            // A grid of swatches rather than a picker: a theme is a pair of colours, and the
            // control should show what it does. Named as well as drawn, though -- Sepia and
            // Paper are both cream, and Custom is whatever the reader last picked, so four of
            // the eight cannot be told apart by sight alone.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 12) {
                ForEach(ReaderTheme.allCases, id: \.self) { theme in
                    ThemeSwatch(
                        theme: theme,
                        settings: settings,
                        isSelected: settings.theme == theme
                    ) {
                        settings.theme = theme
                    }
                }
            }
            .padding(.vertical, 4)

            if settings.theme == .custom {
                ColorPicker(
                    "Background",
                    selection: hexBinding(
                        \.customBackgroundHex,
                        fallback: ReaderTheme.custom.backgroundHex
                    ),
                    supportsOpacity: false
                )
                ColorPicker(
                    "Text",
                    selection: hexBinding(\.customTextHex, fallback: ReaderTheme.custom.textHex),
                    supportsOpacity: false
                )
            }

            if settings.theme != nil {
                Button("Use the publisher's colours") { settings.theme = nil }
                    .font(.subheadline)
            }
        } header: {
            Text("Theme")
        } footer: {
            // Worth saying out loud, because the alternative is a reader wondering why one book
            // ignores the setting: with no theme chosen, nothing is overridden at all.
            if settings.theme == nil {
                Text("The book's own colours are being used.")
            }
        }
    }

    // MARK: - Text

    private var textSection: some View {
        Section("Text") {
            LabeledSlider(
                label: "Size",
                value: $settings.fontSize,
                range: ReaderSettingRange.fontSize,
                step: ReaderSettingRange.fontSizeStep,
                valueLabel: "\(Int((settings.fontSize * 100).rounded()))%"
            )

            OptionRow(
                label: "Font",
                options: [nil] + ReaderFontFamily.allCases.map { Optional($0) },
                selection: $settings.fontFamily,
                title: { $0?.label ?? "Book" }
            )

            OptionRow(
                label: "Align",
                options: [nil] + ReaderTextAlign.allCases.map { Optional($0) },
                selection: typographyBinding(\.textAlign),
                title: { $0?.label ?? "Book" }
            )

            OptionRow(
                label: "Line Height",
                options: [nil] + ReaderLineHeight.allCases.map { Optional($0) },
                selection: typographyBinding(\.lineHeight),
                title: { $0?.label ?? "Book" }
            )
        }
    }

    // MARK: - Layout

    private var layoutSection: some View {
        Section {
            OptionRow(
                label: "Pages",
                options: ReaderLayout.allCases,
                selection: $settings.layout,
                title: \.label
            )

            // Readium gates `columnCount` on `!scroll` -- columns and continuous scrolling are
            // mutually exclusive by construction, so the row is disabled rather than silently
            // ignored.
            OptionRow(
                label: "Columns",
                options: ReaderColumnCount.allCases,
                selection: $settings.columnCount,
                title: \.label
            )
            .disabled(settings.layout == .scrolled)

            LabeledSlider(
                label: "Side Margins",
                value: Binding(
                    get: { settings.pageMargins ?? 1.0 },
                    set: { settings.pageMargins = $0 }
                ),
                range: ReaderSettingRange.pageMargins,
                step: ReaderSettingRange.pageMarginsStep,
                valueLabel: settings.pageMargins.map { String(format: "%.1f×", $0) } ?? "Default"
            )

            LabeledSlider(
                label: "Top & Bottom",
                value: $settings.verticalMargin,
                range: ReaderSettingRange.verticalMargin,
                step: ReaderSettingRange.verticalMarginStep,
                valueLabel: settings.verticalMargin > 0
                    ? "\(Int(settings.verticalMargin))pt"
                    : "Default"
            )
        } header: {
            Text("Layout")
        } footer: {
            // The inset is the larger of this and the safe area, so the first few steps do
            // nothing on a notched phone. Saying so beats a slider that appears to be broken.
            Text("Added above and below the text, on top of the space the screen already needs.")
        }
    }

    // MARK: - Spacing

    private var spacingSection: some View {
        Section {
            Toggle("Use the publisher's styles", isOn: $settings.publisherStyles)

            LabeledSlider(
                label: "Paragraph Spacing",
                value: spacingBinding(\.paragraphSpacing),
                range: ReaderSettingRange.paragraphSpacing,
                step: ReaderSettingRange.paragraphSpacingStep,
                valueLabel: Self.spacingLabel(settings.paragraphSpacing)
            )
            LabeledSlider(
                label: "Paragraph Indent",
                value: spacingBinding(\.paragraphIndent),
                range: ReaderSettingRange.paragraphIndent,
                step: ReaderSettingRange.paragraphIndentStep,
                valueLabel: Self.spacingLabel(settings.paragraphIndent)
            )
            LabeledSlider(
                label: "Word Spacing",
                value: spacingBinding(\.wordSpacing),
                range: ReaderSettingRange.wordSpacing,
                step: ReaderSettingRange.wordSpacingStep,
                valueLabel: Self.spacingLabel(settings.wordSpacing)
            )
            LabeledSlider(
                label: "Letter Spacing",
                value: spacingBinding(\.letterSpacing),
                range: ReaderSettingRange.letterSpacing,
                step: ReaderSettingRange.letterSpacingStep,
                valueLabel: Self.spacingLabel(settings.letterSpacing)
            )
            Toggle(
                "Hyphenate",
                isOn: Binding(
                    get: { settings.hyphens ?? (settings.textAlign == .justify) },
                    set: {
                        settings.hyphens = $0
                        settings.publisherStyles = false
                    }
                )
            )
        } header: {
            Text("Spacing")
        } footer: {
            // Not a disclaimer -- it is the actual contract. Readium's own
            // `EPUBPreferencesEditor` marks every row in this section, plus Align and Line
            // Height above, as ineffective while `publisherStyles` is on.
            Text("Spacing, alignment and line height only apply when the publisher's styles are off. Changing any of them turns them off.")
        }
    }

    // MARK: - Page numbers

    /// Forces a fresh measurement of the whole book.
    ///
    /// There is otherwise no way out of two states that cannot correct themselves: a page count
    /// left wrong by a measurement that gave up on some chapter, and a cached progress percentage
    /// sitting behind the reader's real position. Both are cache entries under a fingerprint that
    /// has not changed, so nothing recomputes them on its own.
    private var recalculateSection: some View {
        Section {
            Button("Recalculate Page Numbers", action: onRecalculate)
                .disabled(settings.layout == .scrolled)
        } footer: {
            // Scrolled layout has no pages to count: a resource is one continuous column, so the
            // viewport covers all of it and every count is 1.
            Text(settings.layout == .scrolled
                ? "Not available while scrolling -- a continuous page has no page numbers to count."
                : "Fixes a page count left wrong by an interrupted count, or a percentage stuck behind where you actually are."
            )
        }
    }

    // MARK: - Bindings

    /// Writes through to a typography field *and* turns publisher styles off, because Readium
    /// will otherwise ignore the value. Android does the same thing at each of its call sites;
    /// one binding here keeps it from being forgotten at one of them.
    private func typographyBinding<Value>(
        _ keyPath: WritableKeyPath<ReaderSettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: {
                settings[keyPath: keyPath] = $0
                settings.publisherStyles = false
            }
        )
    }

    /// The same, for the optional `Double` sliders: nil reads as 0, and writing turns publisher
    /// styles off.
    private func spacingBinding(
        _ keyPath: WritableKeyPath<ReaderSettings, Double?>
    ) -> Binding<Double> {
        Binding(
            get: { settings[keyPath: keyPath] ?? 0 },
            set: {
                settings[keyPath: keyPath] = $0
                settings.publisherStyles = false
            }
        )
    }

    private func hexBinding(
        _ keyPath: WritableKeyPath<ReaderSettings, String?>,
        fallback: String
    ) -> Binding<Color> {
        Binding(
            get: { Color(hexString: settings[keyPath: keyPath] ?? fallback) ?? .white },
            set: { settings[keyPath: keyPath] = $0.hexString }
        )
    }

    private static func spacingLabel(_ value: Double?) -> String {
        guard let value, value > 0 else { return "Default" }
        return String(format: "%.2f", value)
    }
}

/// The Display rows: the chapter-title switch, and what the footer at the bottom of the page
/// says.
///
/// Its own view rather than another `private var` on the sheet, so it can be rendered on its
/// own: it is the last section of a long form, which puts it below the fold at every size the
/// screenshot harness captures, and these rows appear and disappear in groups depending on the
/// mode -- which is exactly the behaviour worth looking at.
struct ReaderDisplaySettings: View {

    @Binding var settings: ReaderSettings

    var body: some View {
        Section {
            Toggle("Show chapter title", isOn: $settings.showChapterTitle)

            // A menu rather than the segmented pickers the rest of the sheet uses: six options,
            // two of whose labels are four words long, do not fit side by side on a phone.
            Picker("Position", selection: $settings.positionDisplayMode) {
                ForEach(PositionDisplayMode.allCases, id: \.self) { mode in
                    // The sample is the row's real explanation. "Page + Percent" and "Chapter
                    // Page + Percent" differ only in which page they count, which no label short
                    // enough to fit conveys; seeing "206 of 272 (75.7%)" next to "4 of 12
                    // (75.7%)" settles it at a glance.
                    VStack(alignment: .leading, spacing: 1) {
                        Text(mode.label)
                        if let sample = mode.sample {
                            Text(sample)
                                .font(.caption)
                                .foregroundStyle(IshiTheme.onSurfaceVariant)
                        }
                    }
                    .tag(mode)
                }
            }

            if settings.positionDisplayMode == .custom {
                // Per-fact placement replaces the single alignment row below: each fact gets its
                // own slot, several may share one, and any may be switched off.
                OptionRow(
                    label: "Percent",
                    options: PositionSlot.allCases,
                    selection: $settings.positionPercentSlot,
                    title: \.label
                )
                OptionRow(
                    label: "Book Page",
                    options: PositionSlot.allCases,
                    selection: $settings.positionBookPageSlot,
                    title: \.label
                )
                OptionRow(
                    label: "Chapter Page",
                    options: PositionSlot.allCases,
                    selection: $settings.positionChapterPageSlot,
                    title: \.label
                )
                Toggle("Separate with a middot", isOn: $settings.positionSlotsUseMiddot)
            } else if settings.positionDisplayMode != .off {
                OptionRow(
                    label: "Alignment",
                    options: PositionDisplayAlignment.allCases,
                    selection: $settings.positionDisplayAlignment,
                    title: \.label
                )
            }
        } header: {
            Text("Display")
        } footer: {
            if settings.positionDisplayMode == .custom {
                Text(settings.positionSlotsUseMiddot
                    ? "Two facts in the same slot are joined with a middot: \"206 of 272 · 75.7%\"."
                    : "Two facts in the same slot are joined with parentheses: \"206 of 272 (75.7%)\"."
                )
            }
        }
    }
}

// MARK: - Rows

/// One theme, drawn in its own colours.
private struct ThemeSwatch: View {

    let theme: ReaderTheme
    let settings: ReaderSettings
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.appSettings) private var appSettings

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                // "Aa" rather than a plain colour block: a theme is a *pair* of colours, and the
                // contrast between them is the thing being chosen.
                Text("Aa")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(textColor)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(
                        backgroundColor,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(alignment: .topTrailing) {
                        // Drawn in the theme's *own* text colour, which contrasts with its own
                        // background by construction. A ring alone does not survive this grid:
                        // against a black or navy swatch an onSurface border is invisible in
                        // light mode, and four of the eight themes are dark.
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(textColor, backgroundColor)
                                .padding(3)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? IshiTheme.accent(appSettings.accentColor)
                                    : IshiTheme.outline,
                                lineWidth: isSelected ? 2 : 1
                            )
                    }

                Text(theme.label)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? IshiTheme.onSurface : IshiTheme.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(theme.label)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    /// `.custom` previews the reader's own pair, so the swatch is not lying about what picking it
    /// would do.
    private var backgroundColor: Color {
        let hex = theme == .custom
            ? (settings.customBackgroundHex ?? theme.backgroundHex)
            : theme.backgroundHex
        return Color(hexString: hex) ?? .white
    }

    private var textColor: Color {
        let hex = theme == .custom
            ? (settings.customTextHex ?? theme.textHex)
            : theme.textHex
        return Color(hexString: hex) ?? .black
    }
}

/// A label, a slider, and the value as the control's own caption.
///
/// The value sits beside the label rather than under the slider so the row reads as one line of
/// text at any Dynamic Type size -- a `Form` row that wraps a trailing number onto its own line
/// looks like a layout bug.
private struct LabeledSlider: View {

    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer(minLength: 8)
                Text(valueLabel)
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
                    .monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A label on the left and a segmented picker on the right, which is what every one of these rows
/// wants and what `Picker(.segmented)` inside a `Form` row does not give on its own.
private struct OptionRow<Option: Hashable>: View {

    let label: String
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
            Picker(label, selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(title(option)).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

#if DEBUG
#Preview("Reader settings") {
    @Previewable @State var settings = ReaderSettings()
    ReaderSettingsSheet(settings: $settings, isModified: false, onReset: {}, onRecalculate: {})
}

#Preview("Reader settings, custom theme") {
    @Previewable @State var settings = ReaderSettings(
        theme: .custom,
        customBackgroundHex: "#1E1B2E",
        customTextHex: "#E8E4F0",
        fontFamily: .openDyslexic,
        fontSize: 1.3,
        lineHeight: .relaxed
    )
    ReaderSettingsSheet(settings: $settings, isModified: true, onReset: {}, onRecalculate: {})
}
#endif
