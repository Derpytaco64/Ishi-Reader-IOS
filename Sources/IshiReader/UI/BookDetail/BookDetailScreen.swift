import SwiftUI

public struct BookDetailScreen: View {

    @State private var model: BookDetailViewModel
    private let onRead: ((Book) -> Void)?
    private let onOpenSeries: ((Book) -> Void)?

    /// - Parameter onRead: Nil where there is nothing to open the book *with*. The reader arrives
    ///   in the next phase, so the shell passes nil and the action is shown disabled and
    ///   explained rather than silently doing nothing.
    public init(
        model: BookDetailViewModel,
        onRead: ((Book) -> Void)? = nil,
        onOpenSeries: ((Book) -> Void)? = nil
    ) {
        self._model = State(initialValue: model)
        self.onRead = onRead
        self.onOpenSeries = onOpenSeries
    }

    public var body: some View {
        BookDetailContent(model: model, onRead: onRead, onOpenSeries: onOpenSeries)
            // Re-read on every appearance, not only the first: coming back from the reader has to
            // move the dial, and on iOS that is a reappearance rather than a fresh navigation.
            .task { await model.refresh() }
    }
}

/// The rendering, with no loading of its own, so the screenshot harness can capture each state.
struct BookDetailContent: View {

    let model: BookDetailViewModel
    let onRead: ((Book) -> Void)?
    let onOpenSeries: ((Book) -> Void)?

    @Environment(\.appSettings) private var settings

    /// Which annotations the section is showing. Local to the screen, like the reader panel's.
    @State private var annotationFilter: AnnotationFilter = .all

    private var book: Book { model.book }
    private var accent: Color { IshiTheme.accent(settings.accentColor) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                primaryAction
                chipRow(model.metadataChips)
                if !book.tags.isEmpty {
                    section("Genres") { chipRow(book.tags) }
                }
                if !book.narrators.isEmpty {
                    section("Narrators") { chipRow([book.narrators.joined(separator: ", ")]) }
                }
                if let description = book.description, !description.isEmpty {
                    section("Description") {
                        Text(description)
                            .font(.body)
                            .foregroundStyle(IshiTheme.onSurface)
                    }
                }
                if model.hasAnnotations { annotations }
            }
            .padding(16)
            // Every piece of text here is selectable, the same way the Android version wraps its
            // whole body: a description, a publisher or a date is something people copy.
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity)
        .background(IshiTheme.background)
        .navigationTitle(book.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(
            isPresented: Binding(
                get: { model.noteDraft != nil },
                // Dismissing only -- see the reader's own editor, and finding 64 for why saving
                // must not go through here.
                set: { if !$0 { model.dismissNoteDraft() } }
            )
        ) {
            if let draft = model.noteDraft {
                NoteEditorSheet(
                    draft: draft,
                    onSave: { text in Task { await model.saveNoteDraft(text: text) } },
                    onDelete: nil
                )
            }
        }
    }

    // MARK: - Annotations

    /// This book's highlights, bookmarks and notes, in the same rows the reader's panel uses.
    ///
    /// Read-only but for deleting and editing a note: there is no page on screen here to jump to,
    /// and opening the book at an annotation is a reader concern. Android's section jumps straight
    /// into the reader at the locator; that needs the reader to accept a target position, which is
    /// a change to how a book opens rather than anything to do with annotations, so it is noted in
    /// the plan rather than smuggled in here.
    @ViewBuilder
    private var annotations: some View {
        section("Annotations") {
            Picker("Show", selection: $annotationFilter) {
                ForEach(AnnotationFilter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)

            let rows = AnnotationRows.rows(
                highlights: model.highlights,
                bookmarks: model.bookmarks,
                notes: model.notes,
                filter: annotationFilter
            )

            if rows.isEmpty {
                Text("No \(annotationFilter == .all ? "annotations" : annotationFilter.title.lowercased()) in this book")
                    .font(.footnote)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
                    .padding(.vertical, 4)
            } else {
                // Not a `List`: this screen is one long `ScrollView`, and a list inside it needs a
                // fixed height to lay out at all -- which is how a section like this ends up with
                // its own inner scroll bar. The cost is the swipe actions the reader's panel has,
                // so the buttons here are explicit.
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack(alignment: .top, spacing: 8) {
                            AnnotationRowView(
                                row: row,
                                locationLabel: AnnotationRows.locationLabel(
                                    locator: row.locator,
                                    totalPositions: nil,
                                    pageCount: nil
                                )
                            )

                            if row.kind == .note {
                                Button { model.editNote(row) } label: {
                                    Image(systemName: "pencil")
                                        .font(.footnote)
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Edit note")
                            }

                            Button { Task { await model.delete(row) } } label: {
                                Image(systemName: "trash")
                                    .font(.footnote)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Delete")
                        }
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        .padding(.vertical, 8)

                        if row.id != rows.last?.id { Divider() }
                    }
                }

                // Oldest first and every kind at once, which is the document's own order rather
                // than the list's -- see `AnnotationsMarkdown`.
                ShareLink(
                    item: model.annotationsDocument,
                    preview: SharePreview(model.annotationsDocument.filename)
                ) {
                    Label("Export as Markdown", systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.medium))
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Header

    /// Audiobook art is square, like an album cover, rather than the portrait 2:3 book jacket
    /// everything else uses.
    private static let coverWidth: CGFloat = 120
    private var coverHeight: CGFloat {
        book.isAudiobook ? Self.coverWidth : Self.coverWidth * 3 / 2
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            // Both dimensions, not a width plus an aspect ratio. `.frame(width:)` fixes only the
            // width, and a following `.aspectRatio(_:contentMode: .fit)` sits *outside* that
            // frame -- all it can do is reshape the proposal the frame then ignores, so the cover
            // stretched to whatever height the text column beside it happened to be. Every
            // screenshot of this screen had a cover of a different shape, and an audiobook's was
            // portrait rather than square. `BookCoverCard` gets away with the same pair only
            // because its frame is `maxWidth: .infinity` and can accept the reshaped proposal.
            CoverImage(url: model.coverURL, title: book.title, isAudiobook: book.isAudiobook)
                .frame(width: Self.coverWidth, height: coverHeight)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(IshiTheme.onSurface)
                if let subtitle = book.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                }
                if !book.author.isEmpty {
                    Text(book.author)
                        .font(.subheadline)
                        .foregroundStyle(IshiTheme.onSurface)
                }
                if let seriesLabel = model.seriesLabel {
                    seriesRow(seriesLabel)
                }
                if book.isAudiobook {
                    Text("Audiobook")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accent)
                }
                if let percent = model.percentRead {
                    progress(percent).padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Tappable where there is somewhere to go. The series screen owns that navigation, so a
    /// caller with no way to reach it -- a preview, a screenshot -- gets plain text rather than a
    /// button that does nothing.
    @ViewBuilder
    private func seriesRow(_ label: String) -> some View {
        if let onOpenSeries {
            Button { onOpenSeries(book) } label: {
                HStack(spacing: 2) {
                    Text(label)
                    Image(systemName: "chevron.right").font(.caption2)
                }
                .font(.footnote)
                .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
        } else {
            Text(label)
                .font(.footnote)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
        }
    }

    private func progress(_ percent: Double) -> some View {
        HStack(spacing: 12) {
            ProgressDial(percent: percent, accent: accent)
            if let timeRemaining = model.timeRemaining {
                Text("Time remaining: \(timeRemaining)")
                    .font(.caption)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
            }
        }
    }

    // MARK: - Action

    private var primaryAction: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                onRead?(book)
            } label: {
                Label(model.primaryActionTitle, systemImage: book.isAudiobook ? "play.fill" : "book.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(IshiTheme.onAccent(settings.accentColor))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        accent.opacity(onRead == nil ? 0.4 : 1),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(onRead == nil)

            // Said out loud rather than left as a button that looks live and does nothing. This
            // build is installed to look at the shell, so a dead control with no explanation
            // would read as a bug in it.
            if onRead == nil {
                Text(
                    book.isAudiobook
                        ? "Playback arrives with the audiobook player."
                        : "Opening books arrives with the reader."
                )
                .font(.caption)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
            }
        }
    }

    // MARK: - Pieces

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(IshiTheme.onSurface)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func chipRow(_ values: [String]) -> some View {
        if !values.isEmpty {
            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(values, id: \.self) { value in
                    Text(value)
                        .font(.caption)
                        .foregroundStyle(IshiTheme.onSurface)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(IshiTheme.surfaceVariant, in: Capsule())
                }
            }
        }
    }
}

/// The percentage, as a ring with the number inside it. Ports the website's `ReadProgressDial`.
struct ProgressDial: View {
    let percent: Double
    let accent: Color
    var diameter: CGFloat = 56

    private var fraction: Double { min(1, max(0, percent / 100)) }

    var body: some View {
        ZStack {
            Circle().stroke(IshiTheme.surfaceVariant, lineWidth: 4)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                // Starts at the top and runs clockwise, which is what a progress ring means;
                // SwiftUI's own zero angle is at three o'clock.
                .rotationEffect(.degrees(-90))
            Text(formatPercent(percent / 100))
                .font(.caption2)
                .foregroundStyle(IshiTheme.onSurface)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityLabel("\(formatPercent(percent / 100)) read")
    }
}

#if DEBUG
#Preview("Book detail") {
    NavigationStack {
        BookDetailContent(
            model: .preview(book: BookDetailViewModel.previewBook, percentRead: 42.5),
            onRead: { _ in },
            onOpenSeries: { _ in }
        )
    }
}
#endif
