import SwiftUI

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

    let model: ReaderViewModel
    let onClose: () -> Void

    @Environment(\.appSettings) private var settings

    var body: some View {
        ZStack {
            // Under the navigator, so the margins Readium leaves around the text are the reader's
            // colour rather than a flash of whatever was behind the screen.
            IshiTheme.background.ignoresSafeArea()

            if let navigator = model.navigator {
                // `ignoresSafeArea` because the navigator's own content insets already account
                // for the safe area -- letting SwiftUI inset it as well would double the margin
                // at the top and bottom of every page.
                EPUBNavigatorView(navigator: navigator)
                    .ignoresSafeArea()
            }

            if model.isLoading { loading }
            if let message = model.errorMessage { failure(message) }

            chrome
        }
        // Hidden with the chrome, so a page of text is the whole screen. Readium's default content
        // insets are sized to survive this without reflowing the page.
        .statusBarHidden(!model.isChromeVisible)
        .animation(.easeInOut(duration: 0.2), value: model.isChromeVisible)
    }

    // MARK: - Chrome

    /// Title and a way out, over the top of the page.
    ///
    /// Only ever at the top: Android's reader also has a bottom bar with a chapter slider and a
    /// page count, and both of those are later slices -- the slider needs the position work (3d)
    /// and the count needs the sweeper (3g). A bar with nothing in it would be worse than none.
    private var chrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Close")

                Text(model.book.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)
            }
            .foregroundStyle(IshiTheme.onSurface)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.bar)

            Spacer(minLength: 0)
        }
        .opacity(model.isChromeVisible ? 1 : 0)
        // Without this the invisible bar keeps swallowing taps along the top edge, which is where
        // the page-turn zone is.
        .allowsHitTesting(model.isChromeVisible)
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
