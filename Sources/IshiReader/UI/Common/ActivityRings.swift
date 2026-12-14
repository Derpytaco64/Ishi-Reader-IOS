import SwiftUI

/// The two rings around the avatar: what is downloading, and whether anything is syncing.
///
/// Ports `DownloadProgressRing` and `SyncProgressRing`, which sit in the same place on Android --
/// around the user avatar in the top bar, the one piece of chrome every tab shares. Putting them
/// anywhere else would mean a screen that happens to be open deciding whether background work is
/// visible.
public struct ActivityRings<Content: View>: View {

    @Environment(\.appSettings) private var settings

    private let downloads: [DownloadProgress]
    private let isSyncing: Bool
    private let content: Content

    public init(
        downloads: [DownloadProgress],
        isSyncing: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.downloads = downloads
        self.isSyncing = isSyncing
        self.content = content()
    }

    private var accent: Color { IshiTheme.accent(settings.accentColor) }

    public var body: some View {
        content
            // Outside the avatar rather than over it: the avatar is 28pt in a toolbar and a ring
            // drawn on top of it would cover the face it is there to show.
            //
            // The two rings are deliberately unalike. Drawn at the same weight three points
            // apart, at toolbar size they merged into one thick gold line and a reader could not
            // have told a download from a sync -- which the first capture showed plainly. The
            // download ring is now the heavier of the two and sits tight against the avatar; the
            // sync ring is a thin arc further out.
            .padding(2)
            .overlay { DownloadRing(downloads: downloads, accent: accent) }
            .padding(4)
            .overlay { SyncRing(isSyncing: isSyncing, accent: accent) }
    }
}

/// One arc per download, each weighted by that book's size, filling clockwise from twelve.
///
/// Weighted because a 400MB audiobook and a 2MB EPUB downloading together are not two equal
/// halves of the wait. A download whose size the server never announced takes an equal share --
/// there is nothing to weight it by, and leaving it out entirely would make the ring claim the
/// remaining book was the only one.
struct DownloadRing: View {

    let downloads: [DownloadProgress]
    let accent: Color

    private var weights: [Double] {
        let largestKnown = downloads.compactMap(\.totalBytes).max().map(Double.init) ?? 1
        return downloads.map { download in
            guard let total = download.totalBytes, total > 0 else { return largestKnown }
            return Double(total)
        }
    }

    var body: some View {
        if !downloads.isEmpty {
            Canvas { context, size in
                let total = weights.reduce(0, +)
                guard total > 0 else { return }
                let gap = downloads.count > 1 ? 6.0 : 0
                var start = -90.0

                for (download, weight) in zip(downloads, weights) {
                    let sweep = 360 * (weight / total)
                    let drawn = max(0, sweep - gap)
                    let from = start + gap / 2
                    // An unknown total draws a full, still arc rather than nothing: something is
                    // downloading, and the ring should say so even when it cannot say how far.
                    let fraction = download.fraction ?? 1
                    context.stroke(
                        arc(in: size, width: downloadRingWidth, from: from, sweep: drawn),
                        with: .color(accent.opacity(0.25)),
                        style: stroke(downloadRingWidth)
                    )
                    context.stroke(
                        arc(in: size, width: downloadRingWidth, from: from, sweep: drawn * fraction),
                        with: .color(accent),
                        style: stroke(downloadRingWidth)
                    )
                    start += sweep
                }
            }
        }
    }
}

/// Circles while a sync is running, then closes into a full ring and fades, so the end of a sync
/// is something you can see rather than something that merely stops.
struct SyncRing: View {

    let isSyncing: Bool
    let accent: Color

    @State private var rotation: Double = 0
    @State private var completion: Double = 0

    var body: some View {
        Canvas { context, size in
            if isSyncing {
                // A `GraphicsContext` rotates about its origin, which is the top-left corner --
                // not the centre, the way Compose's `rotate` does. Without moving the origin
                // first the arc swings around the corner of the avatar instead of around it.
                context.translateBy(x: size.width / 2, y: size.height / 2)
                context.rotate(by: .degrees(rotation))
                context.translateBy(x: -size.width / 2, y: -size.height / 2)
                context.stroke(
                    arc(in: size, width: syncRingWidth, from: -90, sweep: 110),
                    with: .color(accent),
                    style: stroke(syncRingWidth)
                )
            } else if completion > 0 {
                context.stroke(
                    arc(in: size, width: syncRingWidth, from: -90, sweep: 360),
                    with: .color(accent.opacity(completion)),
                    style: stroke(syncRingWidth)
                )
            }
        }
        .onAppear { if isSyncing { spin() } }
        .onChange(of: isSyncing) { wasSyncing, nowSyncing in
            if nowSyncing {
                spin()
            } else if wasSyncing {
                completion = 1
                withAnimation(.easeOut(duration: 0.5).delay(0.3)) { completion = 0 }
            }
        }
    }

    private func spin() {
        rotation = 0
        withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) {
            rotation = 360
        }
    }
}

// MARK: - Drawing

/// The heavier of the two, and the one with a track behind it: a download has a definite extent
/// and should read as a ring being filled.
private let downloadRingWidth: CGFloat = 2.5

/// Thin, because a sync is a single travelling arc with no end state to fill towards.
private let syncRingWidth: CGFloat = 1.5

private func stroke(_ width: CGFloat) -> StrokeStyle {
    StrokeStyle(lineWidth: width, lineCap: .round)
}

/// An arc inset by half the stroke, so a ring drawn at the edge of its frame is not clipped in
/// half -- a `Canvas` does not grow to fit what is stroked into it.
private func arc(in size: CGSize, width: CGFloat, from startDegrees: Double, sweep: Double) -> Path {
    let radius = (min(size.width, size.height) - width) / 2
    var path = Path()
    path.addArc(
        center: CGPoint(x: size.width / 2, y: size.height / 2),
        radius: max(0, radius),
        startAngle: .degrees(startDegrees),
        endAngle: .degrees(startDegrees + sweep),
        clockwise: false
    )
    return path
}

#if DEBUG
#Preview("Rings") {
    VStack(spacing: 28) {
        ActivityRings(
            downloads: [DownloadProgress(manifestURL: "a", receivedBytes: 40, totalBytes: 100)],
            isSyncing: false
        ) {
            AvatarCircle(name: "Guest", url: nil, diameter: 28)
        }
        ActivityRings(
            downloads: [
                DownloadProgress(manifestURL: "a", receivedBytes: 40, totalBytes: 100),
                DownloadProgress(manifestURL: "b", receivedBytes: 10, totalBytes: 900),
            ],
            isSyncing: true
        ) {
            AvatarCircle(name: "Guest", url: nil, diameter: 28)
        }
        ActivityRings(downloads: [], isSyncing: true) {
            AvatarCircle(name: "Guest", url: nil, diameter: 28)
        }
    }
    .padding(40)
}
#endif
