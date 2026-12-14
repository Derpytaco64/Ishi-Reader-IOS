import Combine
import SwiftUI
import UIKit

/// The reader, presented over everything else.
public struct ReaderScreen: View {

    @State private var model: ReaderViewModel
    private let onClose: () -> Void

    public init(model: ReaderViewModel, onClose: @escaping () -> Void) {
        self._model = State(initialValue: model)
        self.onClose = onClose
    }

    public var body: some View {
        // Closing waits for the position writes to land first. Without it, shutting the reader on
        // the page just turned can outrun the save of that page, and the book reopens one page
        // back -- the single most noticeable way a reader can feel broken.
        ReaderContent(model: model, onClose: { Task { await model.flushSaves(); onClose() } })
            .task { await model.load() }
    }
}

/// The rendering, with no loading of its own, so the screenshot harness can capture each state.
///
/// Every state but the book itself, that is: the page is a web view, which no harness running
/// without a loaded network and a settled run loop can show. The loading and failure states are
/// ordinary SwiftUI and are exactly the ones worth looking at, since a reader that cannot open a
/// book is what a user on a flaky self-hosted server meets first.
struct ReaderContent: View {

    @Bindable var model: ReaderViewModel
    let onClose: () -> Void

    @Environment(\.appSettings) private var settings
    @Environment(\.scenePhase) private var scenePhase

    /// The colours the two page overlays draw themselves in -- the *book's* theme, not the app's.
    private var pageColors: ReaderPageColors {
        ReaderPageColors(settings: model.settings)
    }

    /// The chrome is the layout root, and the page is a *background* behind it.
    ///
    /// Not a `ZStack` of the three, which is what this was. A sibling that ignores the safe area
    /// consumes it for the whole stack, so the chrome was laid out edge to edge: the back button
    /// and the book's title sat under the Dynamic Island, and -- once there was anything down
    /// there -- the position footer and the scrub bar sat under the home indicator. A background
    /// never changes the layout of what it is behind, so the page can go full-bleed while the
    /// chrome keeps its insets.
    var body: some View {
        chrome
            .overlay {
                if model.isLoading { loading }
                if let message = model.errorMessage { failure(message) }
            }
            .overlay { highlightCard }
            .background { page }
            // Hidden with the chrome, so a page of text is the whole screen. Readium's default
            // content insets are sized to survive this without reflowing the page.
            .statusBarHidden(!model.isChromeVisible)
            .animation(.easeInOut(duration: 0.2), value: model.isChromeVisible)
            .animation(.easeInOut(duration: 0.2), value: model.returnLocator)
            .animation(.easeInOut(duration: 0.2), value: model.footer)
            .sheet(isPresented: $model.isShowingContents) {
                ContentsPanel(entries: model.tableOfContents) { entry in
                    Task { await model.go(to: entry) }
                }
            }
            .sheet(isPresented: $model.isShowingAnnotations) {
                if let annotations = model.annotations {
                    AnnotationsPanel(
                        highlights: annotations.highlights,
                        bookmarks: annotations.bookmarks,
                        notes: annotations.notes,
                        isLoading: annotations.isLoading,
                        totalPositions: model.totalPositions,
                        pageCount: model.pageCount,
                        chapterTitleFor: { model.chapterTitle(for: $0) },
                        onJump: { locator in Task { await model.go(to: locator) } },
                        onDelete: { row in Task { await annotations.delete(row) } },
                        onEditNote: { row in
                            // The panel closes first: the editor is a sheet, and a sheet over a
                            // sheet is presented but not visible.
                            model.isShowingAnnotations = false
                            annotations.editNote(id: row.id)
                        },
                        onBookmarkThisPage: { Task { await model.bookmarkCurrentPage() } }
                    )
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { model.annotations?.noteDraft != nil },
                    // Only the dismissing direction: the draft is set by the editor's own
                    // openers, and a binding that could set it to "present" would have nothing to
                    // present.
                    set: { if !$0 { model.annotations?.dismissNoteDraft() } }
                )
            ) {
                if let annotations = model.annotations, let draft = annotations.noteDraft {
                    NoteEditorSheet(
                        draft: draft,
                        onSave: { text in Task { await annotations.saveNoteDraft(text: text) } },
                        onDelete: draft.isExisting
                            ? { Task { await annotations.deleteNoteDraft() } }
                            : nil
                    )
                }
            }
            .sheet(isPresented: $model.isShowingSettings) {
                ReaderSettingsSheet(
                    settings: $model.settings,
                    isModified: model.isSettingsModified,
                    onReset: model.resetSettings,
                    onRecalculate: model.recalculatePageCounts
                )
            }
            // Measuring a book holds several hidden web views, and iOS answers memory pressure by
            // killing the app rather than by slowing it down -- which, for a reader, means losing
            // their place. So the sweep gives them back whenever the app is not in front, and picks up
            // where it left off on return.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    model.resumeSweep()
                } else {
                    model.suspendSweep()
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIApplication.didReceiveMemoryWarningNotification
                )
            ) { _ in
                model.suspendSweep()
            }
    }

    /// The book, and the colour behind it.
    ///
    /// `ignoresSafeArea` because the navigator's own content insets already account for the safe
    /// area -- letting SwiftUI inset it as well would double the margin at the top and bottom of
    /// every page. The colour is under the navigator so that the margins Readium leaves around
    /// the text are the reader's own rather than a flash of whatever was behind the screen.
    private var page: some View {
        ZStack {
            IshiTheme.background

            if let navigator = model.navigator {
                EPUBNavigatorView(
                    navigator: navigator,
                    onHighlight: { selection in model.beginHighlight(for: selection) },
                    onBookmark: { locator in Task { await model.addBookmark(at: locator) } },
                    onNote: { selection in model.beginNote(for: selection) }
                )
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Chrome

    /// Title and a way out over the top of the page, and the position indicator under it.
    ///
    /// The chapter title sits *behind* the title bar rather than below it, so that it is at the
    /// top of the screen when the chrome is away -- which is when it is wanted -- and simply
    /// covered when the chrome is up, which already names the chapter on its second line. The
    /// chrome's own fade reveals it, so neither needs to know about the other.
    ///
    /// Android instead keeps them stacked and pads the chapter bar by the status-bar inset when
    /// the chrome is hidden. That works there because its bars are added and removed; here the
    /// title bar fades rather than leaving, so it holds its space and a stacked chapter bar would
    /// float in the middle of the page whenever the chrome was away.
    ///
    /// The one thing still missing against Android's reader is the chapter slider.
    private var chrome: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if model.settings.showChapterTitle, let chapter = model.chapterTitle {
                    ReaderChapterTitleBar(title: chapter, colors: pageColors)
                        .allowsHitTesting(false)
                }

                topBar
            }

            // Outside the chrome's opacity on purpose. It persists until it is used or dismissed,
            // with no timeout, so hiding it along with the chrome would strand a reader who had
            // jumped and then tapped the page -- the one case it exists for.
            if model.returnLocator != nil { returnBar }

            Spacer(minLength: 0)

            if model.footer.hasContent {
                ReaderPositionBar(footer: model.footer, colors: pageColors)
                    .allowsHitTesting(false)
            }

            // Added and removed rather than faded like the title bar, so the footer above sits at
            // the bottom of the screen when the chrome is away and rides up over this when it is
            // not -- which is the same stacking Android has, and the alternative is a bar covering
            // the page numbers.
            if model.isChromeVisible, model.canScrub { scrubBar }
        }
        // Explicit, because this is now the layout root and the page behind it is sized to it:
        // a chrome that did not fill the screen would crop the book to its own width.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The colour swatches, when a passage has been selected or an existing highlight tapped.
    ///
    /// Outside the chrome's own fade: a reader who selects text with the chrome hidden has not
    /// asked for the chrome back, and a card that faded with it would be unusable in exactly the
    /// state most reading happens in.
    @ViewBuilder
    private var highlightCard: some View {
        if let annotations = model.annotations, let pending = annotations.pendingHighlight {
            HighlightColorPopover(
                anchor: pending.frame,
                colors: pageColors,
                selected: pending.color,
                onSelect: { color in Task { await annotations.chooseColor(color) } },
                onDelete: pending.isExisting
                    ? { Task { await annotations.deletePendingHighlight() } }
                    : nil,
                onDismiss: annotations.dismissHighlightOptions
            )
            .transition(.opacity)
        }
    }

    /// Drag to anywhere in the book.
    ///
    /// On the app's chrome surface rather than the reader's colours, unlike the two bars above it:
    /// this is a control, not page furniture. Android makes the same distinction for a sharper
    /// reason -- a reading theme's text colour is tuned to sit on that theme's background and can
    /// wash out entirely against the chrome.
    private var scrubBar: some View {
        HStack(spacing: 8) {
            Slider(
                value: Binding(
                    get: { model.scrubValue },
                    set: { model.scrub(to: $0) }
                ),
                in: 0 ... 1,
                onEditingChanged: { isEditing in
                    // Only on release. Navigating per tick would queue a jump for every pixel of
                    // the drag.
                    if !isEditing {
                        Task { await model.commitScrub() }
                    }
                }
            )
            .tint(IshiTheme.accent(settings.accentColor))

            Text(model.scrubPercentText)
                .font(.caption.weight(.medium))
                .monospacedDigit()
                // Fixed, because the text is 4 characters at 9% and 6 at 100%: left to size
                // itself, it would shorten the slider as the reader dragged towards the end of
                // the book, moving the thumb out from under their finger.
                .frame(minWidth: 52, alignment: .trailing)
        }
        .foregroundStyle(IshiTheme.onSurface)
        .padding(.horizontal, 16)
        .padding(.vertical, 2)
        .background(.bar)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: onClose) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Close")

            VStack(alignment: .leading, spacing: 0) {
                Text(model.book.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                // Under the book's title rather than replacing it: knowing which book is open
                // still matters, and the chapter is often missing entirely.
                if let chapter = model.chapterTitle {
                    Text(chapter)
                        .font(.caption)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 0)

            Button { model.isShowingSettings = true } label: {
                Image(systemName: "textformat.size")
                    .font(.body.weight(.medium))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Reading settings")

            Button { model.isShowingAnnotations = true } label: {
                Image(systemName: "bookmark")
                    .font(.body.weight(.medium))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Annotations")
            // Nil only before the book is open, which is also when the chrome has nothing else
            // worth tapping.
            .disabled(model.annotations == nil)

            Button { model.isShowingContents = true } label: {
                Image(systemName: "list.bullet")
                    .font(.body.weight(.medium))
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Contents")
            .disabled(model.tableOfContents.isEmpty)
        }
        .foregroundStyle(IshiTheme.onSurface)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.bar)
        .opacity(model.isChromeVisible ? 1 : 0)
        .allowsHitTesting(model.isChromeVisible)
    }

    /// Undo for a jump out of the contents panel, which is the one navigation a reader cannot
    /// reverse by turning back a page.
    private var returnBar: some View {
        HStack(spacing: 8) {
            Button {
                Task { await model.returnToPreviousPosition() }
            } label: {
                Label("Back to where I was", systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.medium))
            }

            Spacer(minLength: 0)

            Button(action: model.dismissReturn) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: 24, height: 24)
            }
            .accessibilityLabel("Dismiss")
        }
        .buttonStyle(.plain)
        .foregroundStyle(IshiTheme.onSurface)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    // MARK: - States

    private var loading: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            // Indeterminate, and it says so rather than implying a percentage is coming: byte
            // progress arrives in Phase 5 with the per-book download rings.
            Text("Downloading\u{2026}")
                .font(.subheadline)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(IshiTheme.background)
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "book.closed")
                .font(.largeTitle)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(IshiTheme.onSurfaceVariant)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Try Again") { Task { await model.retry() } }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(IshiTheme.onAccent(settings.accentColor))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(
                        IshiTheme.accent(settings.accentColor),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                Button("Close", action: onClose)
                    .font(.subheadline)
            }
            .buttonStyle(.plain)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(IshiTheme.background)
    }
}

/// The contents panel: one flat scrolling list, indented by depth.
///
/// Flat rather than a disclosure tree. A nested EPUB TOC is often one level deep and sometimes
/// five, and collapsing sections hides the thing the panel is for -- finding a chapter. The
/// indent carries the structure and costs nothing to read past.
struct ContentsPanel: View {

    let entries: [TOCEntry]
    let onSelect: (TOCEntry) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(entries) { entry in
                Button { onSelect(entry) } label: {
                    Text(entry.title)
                        .font(.subheadline)
                        .foregroundStyle(IshiTheme.onSurface)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Capped, because an EPUB can nest far deeper than a phone is wide and a
                        // seventh-level heading indented to match would have no room left to read.
                        .padding(.leading, CGFloat(min(entry.depth, 4)) * 14)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

#if DEBUG
#Preview("Reader loading") {
    ReaderContent(model: .preview(isLoading: true), onClose: {})
}

#Preview("Reader failed") {
    ReaderContent(
        model: .preview(errorMessage: "Couldn't reach the server."),
        onClose: {}
    )
}
#endif
