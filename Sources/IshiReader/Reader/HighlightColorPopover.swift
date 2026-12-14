import SwiftUI

/// The five swatches, floating at the passage they apply to.
///
/// Ports the website's `SelectionPopover` colour row: a small card anchored to the selection
/// rather than a sheet or a centred dialog, so the reader's eye stays on the sentence they are
/// about to mark. The same card serves a new highlight and an existing one -- the delete button
/// is the only difference, as on the website.
///
/// **Anchored in the navigator's coordinates, which is why this layer is full-bleed.** A
/// `Selection.frame` is in the navigator view's own space, and the navigator fills the screen
/// edge to edge. A layer that respected the safe area would offset every card by the top inset,
/// putting it a notch's height away from the text it belongs to.
///
/// **Drawn in the page's colours, not the app's**, like the chapter bar and the position bar
/// either side of it -- `.selectionPopover` on the website is `background: var(--th-theme-
/// background); color: var(--th-theme-text)`, the reading theme's own pair. The app's appearance
/// and the book's are separate settings here, so a card that followed the app put a dark slab on
/// a white page for anyone reading a light book in a dark app. Opaque for the same reason the
/// website's is: this floats over running text, and a translucent card is a card with words
/// through it.
struct HighlightColorPopover: View {

    let anchor: CGRect?
    let colors: ReaderPageColors
    let selected: HighlightColor?
    let onSelect: (HighlightColor) -> Void
    /// Non-nil only for an existing highlight.
    let onDelete: (() -> Void)?
    let onDismiss: () -> Void

    private var cardWidth: CGFloat {
        let swatches = CGFloat(HighlightColor.allCases.count)
        return swatches * 38 + (onDelete == nil ? 0 : 38) + 20
    }

    private let cardHeight: CGFloat = 52
    private let margin: CGFloat = 12

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                // A tap anywhere else closes it, matching the website's document-level
                // pointerdown listener. Deliberately not a dimming scrim: this is not a modal,
                // and the page it is about has to stay readable behind it.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }

                card
                    .offset(
                        x: left(in: geometry.size),
                        y: top(in: geometry.size)
                    )
            }
        }
        .ignoresSafeArea()
    }

    private var card: some View {
        HStack(spacing: 8) {
            ForEach(HighlightColor.allCases) { color in
                Button { onSelect(color) } label: {
                    Circle()
                        .fill(color.color)
                        .frame(width: 30, height: 30)
                        .overlay {
                            if color == selected {
                                Circle().strokeBorder(colors.foreground, lineWidth: 2)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(color.rawValue.capitalized)
                .accessibilityAddTraits(color == selected ? [.isSelected] : [])
            }

            if let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.body)
                        .foregroundStyle(colors.foreground)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete highlight")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: cardWidth, height: cardHeight)
        .background(colors.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
    }

    /// Centred on the anchor, then pulled back inside the screen -- a selection near either edge
    /// would otherwise put half the swatches off it.
    private func left(in size: CGSize) -> CGFloat {
        let centred = anchor.map { $0.midX - cardWidth / 2 } ?? (size.width - cardWidth) / 2
        let furthest = max(size.width - cardWidth - margin, margin)
        return min(max(centred, margin), furthest)
    }

    /// Above the passage when there is room, below it when there is not. Above is preferred
    /// because a card below sits over the text the reader is still reading.
    private func top(in size: CGSize) -> CGFloat {
        guard let anchor else { return (size.height - cardHeight) / 2 }
        let fitsAbove = anchor.minY - margin >= cardHeight
        let placed = fitsAbove ? anchor.minY - cardHeight - margin : anchor.maxY + margin
        let furthest = max(size.height - cardHeight - margin, margin)
        return min(max(placed, margin), furthest)
    }
}

#if DEBUG
#Preview("New highlight") {
    ZStack {
        Color(white: 0.95)
        HighlightColorPopover(
            anchor: CGRect(x: 60, y: 300, width: 200, height: 20),
            colors: ReaderPageColors(settings: ReaderSettings()),
            selected: nil,
            onSelect: { _ in },
            onDelete: nil,
            onDismiss: {}
        )
    }
}

#Preview("Existing highlight") {
    ZStack {
        Color(white: 0.95)
        HighlightColorPopover(
            anchor: CGRect(x: 60, y: 300, width: 200, height: 20),
            colors: ReaderPageColors(settings: ReaderSettings()),
            selected: .pink,
            onSelect: { _ in },
            onDelete: {},
            onDismiss: {}
        )
    }
}
#endif
