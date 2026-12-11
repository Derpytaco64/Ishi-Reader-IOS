import SwiftUI

/// Rows of items that wrap, each keeping its own width.
///
/// Ports Android's `FlowRow`, which the chip rows on the book detail screen need and SwiftUI has
/// no container for on iOS 17: `LazyVGrid` gives every column the same width, and a row of pills
/// needs each pill to be exactly as wide as its text.
///
/// Built on the `Layout` protocol rather than `GeometryReader` plus measured state on purpose:
/// layout runs synchronously, with no `onAppear` pass and no extra frame to settle. That matters
/// beyond elegance here, because `ImageRenderer` -- the screenshot harness, and the only way this
/// project can see its own UI -- does not run `onAppear`, so a measure-then-draw container would
/// render as one unwrapped overflowing row in every screenshot.
public struct FlowLayout: Layout {

    public var spacing: CGFloat
    public var lineSpacing: CGFloat

    public init(spacing: CGFloat = 8, lineSpacing: CGFloat = 8) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    public func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = arrange(subviews, maxWidth: maxWidth)
        let height = rows.reduce(0) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let widest = rows.map(\.width).max() ?? 0
        // Reports the proposed width where there is one: a chip row is leading-aligned inside a
        // full-width column, not shrink-wrapped around its longest line.
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    public func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var y = bounds.minY
        for row in arrange(subviews, maxWidth: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    /// Greedy packing, which is what a chip row wants: fill the line, then start a new one. An
    /// item wider than the whole container gets a line of its own rather than being dropped.
    private func arrange(_ subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : size.width + spacing
            if current.width + needed > maxWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row(indices: [index], width: size.width, height: size.height)
            } else {
                current.indices.append(index)
                current.width += needed
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
