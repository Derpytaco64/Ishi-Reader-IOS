import SwiftUI

/// Thin enough to read as a frame rather than a bar. The Continue Reading card keeps its own,
/// more prominent linear progress bar; this is the "everywhere else" treatment.
private let progressBorderWidth: CGFloat = 2.5

/// Cover plus title. Used by the library grid and, later, every Home shelf.
///
/// Takes its progress, availability and selection as parameters rather than reading them from the
/// environment the way the Android version does. Those come from a reading-position repository and
/// a download repository that arrive in Phases 3 and 5; passing them in keeps this view renderable
/// by the screenshot harness today and keeps it honest about what it actually depends on.
public struct BookCoverCard: View {

    private let book: Book
    private let coverURL: URL?
    private let progressPercent: Double?
    private let isDimmed: Bool
    private let isSelected: Bool
    private let uniformCoverSlot: Bool
    private let showProgressBorder: Bool

    /// - Parameters:
    ///   - progressPercent: 0...100, or nil for a book with no known position. Local-only, so a
    ///     whole grid can afford to look it up.
    ///   - isDimmed: Shown at half opacity because the book cannot be opened right now -- offline
    ///     with no local download.
    ///   - uniformCoverSlot: Keeps the portrait 2:3 height even for a square audiobook cover,
    ///     centring the cover inside it. On by default so mixed grids line up; the audiobooks tab
    ///     turns it off, since every card there is square and reserving portrait height would just
    ///     band each row with empty space.
    public init(
        book: Book,
        coverURL: URL?,
        progressPercent: Double? = nil,
        isDimmed: Bool = false,
        isSelected: Bool = false,
        uniformCoverSlot: Bool = true,
        showProgressBorder: Bool = true
    ) {
        self.book = book
        self.coverURL = coverURL
        self.progressPercent = progressPercent
        self.isDimmed = isDimmed
        self.isSelected = isSelected
        self.uniformCoverSlot = uniformCoverSlot
        self.showProgressBorder = showProgressBorder
    }

    /// Audiobook art is conventionally square, like an album cover, rather than the portrait 2:3
    /// book-jacket ratio everything else uses.
    private var coverAspect: CGFloat { book.isAudiobook ? 1 : 2.0 / 3.0 }

    /// The space the card reserves, which is not the same as the cover's own shape when a square
    /// cover is being letterboxed into a portrait row.
    private var slotAspect: CGFloat {
        book.isAudiobook && !uniformCoverSlot ? 1 : 2.0 / 3.0
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            coverSlot
            title
        }
        .opacity(isDimmed ? 0.5 : 1)
        .contentShape(Rectangle())
    }

    private var coverSlot: some View {
        ZStack {
            // Fills the slot so a square cover centres inside a portrait one rather than
            // collapsing the row's height.
            Color.clear

            cover
                .aspectRatio(coverAspect, contentMode: .fit)
                .overlay {
                    if showProgressBorder, let progressPercent {
                        // Matched to the *cover's* bounds, not the slot's: an audiobook in a
                        // portrait slot would otherwise get a border outlining empty space
                        // around a smaller square cover.
                        ProgressBorder(fraction: progressPercent / 100)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected { selectionBadge }
                }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(slotAspect, contentMode: .fit)
    }

    private var cover: some View {
        AsyncImage(url: coverURL) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(contentMode: .fill)
            case .failure:
                placeholder(systemImage: book.isAudiobook ? "headphones" : "book.closed")
            default:
                placeholder(systemImage: nil)
            }
        }
        .clipped()
    }

    /// Also the offline state: a LAN instance's covers are unreachable the moment you leave the
    /// house, so a missing cover is routine rather than an error.
    private func placeholder(systemImage: String?) -> some View {
        ZStack {
            IshiTheme.surfaceVariant
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(IshiTheme.onSurfaceVariant.opacity(0.6))
            }
        }
    }

    private var selectionBadge: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(IshiTheme.onAccent(nil))
            .frame(width: 20, height: 20)
            .background(Color.accentColor, in: Circle())
            .padding(4)
    }

    private var title: some View {
        Text(book.title)
            .font(.caption)
            .foregroundStyle(IshiTheme.onSurface)
            // Two lines always reserved, so a one-line title does not pull its neighbours' titles
            // out of line across a grid row.
            .lineLimit(2, reservesSpace: true)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Traces a fraction of the cover's own rectangular perimeter, clockwise from the top-left
/// corner, over a full-perimeter track.
///
/// A perimeter rather than a bar because it costs no vertical space in a dense grid -- the cover
/// is already the biggest thing on screen, and a bar underneath each one would push titles apart.
struct ProgressBorder: View {
    /// 0...1. Clamped, because a locally-stored percent can exceed 100 after a book is replaced
    /// with a shorter edition.
    let fraction: Double

    var body: some View {
        let clamped = min(1, max(0, fraction))
        ZStack {
            Perimeter()
                .stroke(IshiTheme.outline, lineWidth: progressBorderWidth)
            Perimeter()
                .trim(from: 0, to: clamped)
                .stroke(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: progressBorderWidth, lineCap: .round)
                )
        }
    }

    /// Inset by half the stroke width so the line is not clipped by the cover's own bounds.
    private struct Perimeter: Shape {
        func path(in rect: CGRect) -> Path {
            let inset = progressBorderWidth / 2
            var path = Path()
            path.move(to: CGPoint(x: inset, y: inset))
            path.addLine(to: CGPoint(x: rect.width - inset, y: inset))
            path.addLine(to: CGPoint(x: rect.width - inset, y: rect.height - inset))
            path.addLine(to: CGPoint(x: inset, y: rect.height - inset))
            path.closeSubpath()
            return path
        }
    }
}

#if DEBUG
#Preview {
    let epub = Book(title: "A Fairly Long Book Title That Wraps", author: "Author", cover: "", url: "a")
    let audiobook = Book(
        title: "An Audiobook",
        author: "Author",
        cover: "",
        url: "b",
        isAudiobook: true
    )
    return ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
            BookCoverCard(book: epub, coverURL: nil, progressPercent: 42)
            BookCoverCard(book: epub, coverURL: nil, progressPercent: nil, isDimmed: true)
            BookCoverCard(book: audiobook, coverURL: nil, progressPercent: 88)
            BookCoverCard(book: audiobook, coverURL: nil, uniformCoverSlot: false)
            BookCoverCard(book: epub, coverURL: nil, progressPercent: 10, isSelected: true)
        }
        .padding(12)
    }
    .background(IshiTheme.background)
}
#endif
