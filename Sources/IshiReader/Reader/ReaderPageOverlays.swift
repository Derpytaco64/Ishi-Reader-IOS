import SwiftUI

/// The colours the two page overlays draw themselves in.
///
/// These sit directly against the page, like the text itself, so they follow the *reader's* theme
/// rather than the app's chrome theme -- a white bar across the bottom of a black page would read
/// as a rendering fault. The tap-to-show chrome above stays on the app theme, because it is a set
/// of controls rather than part of the page.
///
/// The fallbacks are white and near-black, matching what Readium renders for a nil theme: nil
/// means "no override", and the toolkit's own default appearance is light.
struct ReaderPageColors: Equatable {

    var background: Color
    var foreground: Color

    init(settings: ReaderSettings) {
        background = Color(hexString: settings.effectiveBackgroundHex ?? "#FFFFFF") ?? .white
        foreground = Color(hexString: settings.effectiveTextHex ?? "#121212") ?? .black
    }

    /// Translucent so a hint of the page shows through and the bar reads as furniture laid over
    /// the text rather than a second surface. 0.85 is Android's figure.
    var barBackground: Color { background.opacity(0.85) }
}

/// The current chapter's title, over the top of the page.
///
/// Distinct from the chapter line in the chrome's title bar, which is only up while the chrome is.
/// This one is the point of the setting: it stays while reading, so a reader who has tapped the
/// chrome away can still tell where they are.
struct ReaderChapterTitleBar: View {

    let title: String
    let colors: ReaderPageColors

    var body: some View {
        Text(title)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(colors.foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(colors.barBackground)
    }
}

/// Everything the footer needs to draw itself, resolved.
///
/// One value rather than five parameters, so the view cannot be handed a combination that makes no
/// sense -- both a single string and a set of slots, say, which are alternatives rather than
/// companions. The model computes this; ``ReaderPositionBar`` only places it.
public struct ReaderFooter: Equatable {

    /// The single string every mode but ``PositionDisplayMode/custom`` renders.
    public var text: String?
    /// Set only for ``PositionDisplayMode/custom``, which places three facts itself.
    public var slots: PositionSlotTexts?
    /// Where ``text`` sits. Ignored when ``slots`` is set.
    public var alignment: PositionDisplayAlignment
    public var isLoading: Bool
    /// 0-1 if the sweep knows how far along it is, nil for an indeterminate spinner.
    public var loadingProgress: Double?

    public init(
        text: String? = nil,
        slots: PositionSlotTexts? = nil,
        alignment: PositionDisplayAlignment = .center,
        isLoading: Bool = false,
        loadingProgress: Double? = nil
    ) {
        self.text = text
        self.slots = slots
        self.alignment = alignment
        self.isLoading = isLoading
        self.loadingProgress = loadingProgress
    }

    /// Whether there is anything at all to draw. The bar is hidden entirely rather than left as an
    /// empty strip of colour across the page.
    public var hasContent: Bool {
        isLoading || text != nil || slots?.isEmpty == false
    }
}

/// The page/percent indicator across the bottom of the page.
///
/// Takes resolved strings rather than a locator so that every decision about *what* to say lives
/// in ``ReaderPositionDisplay``, where it can be tested without a navigator. This type only
/// decides where the strings sit.
struct ReaderPositionBar: View {

    let footer: ReaderFooter
    let colors: ReaderPageColors

    var body: some View {
        content
            .font(.caption.weight(.medium))
            .foregroundStyle(colors.foreground)
            // Wider than the chapter bar's inset so a left- or right-aligned fact clears the
            // screen's own curvature instead of sitting in it.
            .padding(.horizontal, 32)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(colors.barBackground)
            // Outside the background, so this is a gap under the bar rather than more bar.
            .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        if let slots = footer.slots {
            // Three independently aligned siblings rather than an `HStack` of three cells, so the
            // centre fact sits on true screen centre. In a three-way split it would drift
            // off-centre whenever the two side facts differed in width -- which, being page
            // numbers, they almost always do.
            ZStack {
                cell(slots.left, alignment: .leading)
                center(slots.center)
                cell(slots.right, alignment: .trailing)
            }
        } else if footer.isLoading {
            indicator.frame(maxWidth: .infinity, alignment: footer.alignment.frameAlignment)
        } else if let text = footer.text {
            Text(text).frame(maxWidth: .infinity, alignment: footer.alignment.frameAlignment)
        }
    }

    @ViewBuilder
    private func cell(_ text: String?, alignment: Alignment) -> some View {
        if let text {
            Text(text).frame(maxWidth: .infinity, alignment: alignment)
        }
    }

    /// The centre cell, which is also where the sweep's spinner goes.
    ///
    /// One spinner for the whole bar, in the middle, wherever the reader put the page facts: it
    /// stands for the book-wide sweep, not for any one fact, and three of them would read as
    /// three problems.
    ///
    /// Unlike Android, the spinner sits *beside* whatever the centre cell still holds rather than
    /// replacing it. Mid-sweep that is the percent -- a fact that is perfectly valid and that the
    /// suppression rule deliberately keeps showing. Covering it only when the reader happens to
    /// have assigned it to the centre would make the bar's contents depend on the spinner's
    /// position, which is nobody's intent.
    @ViewBuilder
    private func center(_ text: String?) -> some View {
        if footer.isLoading {
            HStack(spacing: 6) {
                indicator
                if let text { Text(text) }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        } else {
            cell(text, alignment: .center)
        }
    }

    /// How far the sweep has got, as a ring.
    ///
    /// Hand-drawn rather than a `ProgressView`: on iOS the circular progress style ignores its
    /// value and spins regardless, so the one shape that can actually show progress is a trimmed
    /// circle. Worth the few lines -- a sweep of a long book takes long enough that "it is
    /// working" and "it is three-quarters done" are different messages.
    @ViewBuilder
    private var indicator: some View {
        if let loadingProgress = footer.loadingProgress {
            ZStack {
                // The track. Without it the filled arc is a bare stroke floating beside the text
                // and reads as a stray bracket rather than as a ring three-fifths full -- there
                // is nothing on screen to say how much of a whole it is.
                Circle()
                    .stroke(colors.foreground.opacity(0.25), lineWidth: 2)

                Circle()
                    .trim(from: 0, to: min(max(loadingProgress, 0.02), 1))
                    .stroke(
                        colors.foreground,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round)
                    )
                    // From the top rather than from three o'clock, where a trim starts.
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 13, height: 13)
            .accessibilityLabel("Counting pages")
            .accessibilityValue("\(Int((loadingProgress * 100).rounded())) percent")
        } else {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.mini)
                .tint(colors.foreground)
                .accessibilityLabel("Counting pages")
        }
    }
}

extension PositionDisplayAlignment {

    /// The `Alignment` that places this setting's text.
    ///
    /// Leading and trailing rather than left and right: the setting names the edge the reader
    /// picked, and in a one-language app those coincide -- but a `Text` placed by `.leading`
    /// behaves correctly if the frame is ever mirrored, where a hard `.left` would not.
    var frameAlignment: Alignment {
        switch self {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}
