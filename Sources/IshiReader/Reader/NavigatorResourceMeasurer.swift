import Foundation
import UIKit
import ReadiumNavigator
import ReadiumShared

/// Measures a resource's page count by actually rendering it, out of sight.
///
/// The real implementation of ``ResourceMeasuring``. There is no headless layout API in Readium
/// -- the pieces that turn preferences into CSS are internal to the navigator -- so reproducing
/// its pagination arithmetic means letting the navigator do it. That is also the only way to be
/// certain the number matches the one the reader will see, which is the whole point.
///
/// **Where this diverges from Android, and why it is simpler here.** `PageCountSweeper.kt` polls
/// the live web view over `evaluateJavascript`, reading the page count out of the DOM and
/// watching image and font load state to know when a resource has stopped reflowing. It has to:
/// its `PaginationListener` fires once and cannot say whether the layout has settled. The Swift
/// toolkit reports the visible progression range on *every* relayout, and
/// ``PageGeometry/pageCount(in:)`` turns that into the count -- so settling here is watching the
/// number stop changing, with no script, no DOM access and no load-state heuristics to go stale
/// against a toolkit upgrade.
///
/// The container must be in a window and laid out, or the web view never renders and every
/// resource times out. It is kept off screen rather than hidden for the same reason Android's is
/// `INVISIBLE` rather than `GONE` -- see ``SweepContainer``.
@MainActor
public final class NavigatorResourceMeasurer: ResourceMeasuring {

    /// How long one resource gets before it is given up on. Generous, because a resource with
    /// large images genuinely takes a while, and a timeout costs a wrong page count rather than
    /// a retry.
    public static let resourceTimeout: Duration = .seconds(4)

    /// How often the settle check looks at the count. Roughly a frame: this interval *is* the
    /// per-resource cost for text, which settles immediately.
    private static let pollInterval: Duration = .milliseconds(32)

    /// How many consecutive identical readings count as settled.
    ///
    /// Three rather than two: Readium debounces its own progression notification by 300ms and
    /// then recomputes the location behind a 100ms poll, so a single repeat can easily be two
    /// reads of one notification rather than evidence that the layout has stopped moving.
    private static let stableReadings = 3

    private let navigator: EPUBNavigatorViewController

    /// The most recent count the viewport has reported, and for which resource.
    private var observed: (href: String, pages: Int)?

    /// The navigator's `delegate` is weak, so whoever builds this must keep it alive for the
    /// length of the sweep -- which the sweeper does, by holding the measurers it was given.
    public init(navigator: EPUBNavigatorViewController) {
        self.navigator = navigator
        navigator.delegate = self
    }

    public func measure(_ link: Link) async -> Int? {
        let href = PageGeometry.key(for: link)
        observed = nil

        guard await navigator.go(to: link, options: NavigatorGoOptions(animated: false)) else {
            return nil
        }

        let deadline = ContinuousClock.now + Self.resourceTimeout
        var lastSeen: Int?
        var repeats = 0

        while ContinuousClock.now < deadline {
            if Task.isCancelled { return nil }
            try? await Task.sleep(for: Self.pollInterval)

            // Only this resource's readings count. A worker's navigator preloads neighbours, and
            // the viewport can briefly describe one of them mid-navigation -- accepting that
            // would record a neighbour's page count against this resource, which is the kind of
            // wrong that looks plausible forever.
            guard let observed, observed.href == href else { continue }

            if observed.pages == lastSeen {
                repeats += 1
                if repeats >= Self.stableReadings { return observed.pages }
            } else {
                lastSeen = observed.pages
                repeats = 1
            }
        }

        // Out of time. The last reading beats nothing: a resource whose images are still arriving
        // has a count that is too low rather than meaningless, and the sweeper's own fallback of
        // one page would be further off.
        return lastSeen
    }
}

// MARK: - Navigator delegate

extension NavigatorResourceMeasurer: EPUBNavigatorDelegate {

    /// The only callback this needs. Everything else on `EPUBNavigatorDelegate` and the three
    /// protocols it refines has a default except `presentError`.
    public func navigator(
        _ navigator: any ViewportObservingNavigator,
        viewportDidChange viewport: NavigatorViewport?
    ) {
        guard
            let resource = viewport?.resources.first,
            let pages = PageGeometry.pageCount(in: resource.progression)
        else {
            return
        }
        observed = (PageGeometry.key(for: resource.href), pages)
    }

    public func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
        Log.reader.error("sweep navigator error: \(String(describing: error), privacy: .public)")
    }
}

/// Somewhere for the sweep's navigators to render where nobody can see them.
///
/// Off screen rather than `isHidden`, and the distinction matters: a hidden view's web view is
/// not guaranteed to lay out or paint, and a sweep over unpainted web views measures nothing. The
/// Android build makes the same distinction for the same reason, in its own vocabulary --
/// `View.INVISIBLE` rather than `View.GONE`.
///
/// Sized to match the real navigator's content area, because the viewport size is itself a layout
/// input: measuring at any other size would produce a page count for a screen the reader does not
/// have. That is also why the size is part of the cache fingerprint.
@MainActor
public final class SweepContainer {

    /// The parent all the measuring navigators are added to.
    public let view: UIView

    private weak var host: UIViewController?
    private var children: [UIViewController] = []

    /// - Parameters:
    ///   - host: The reader's own view controller. The container becomes a subview of its view so
    ///     it inherits a window; nothing renders outside one.
    ///   - size: The real navigator's laid-out content area.
    public init(host: UIViewController, size: CGSize) {
        self.host = host

        // Far enough above the top of the screen to be invisible at any size, while still being
        // a laid-out subview of a view that is in a window.
        view = UIView(frame: CGRect(
            x: 0,
            y: -(size.height + 1000),
            width: size.width,
            height: size.height
        ))
        view.isUserInteractionEnabled = false
        // Not `isHidden`. See the type's own note.
        view.isHidden = false
        host.view.addSubview(view)
        host.view.sendSubviewToBack(view)
    }

    /// Adds one navigator to the container, stacked with the others -- they are never visible, so
    /// overlapping costs nothing and each still gets the full content size to lay out in.
    public func add(_ navigator: EPUBNavigatorViewController) {
        guard let host else { return }

        host.addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigator.view)
        navigator.didMove(toParent: host)
        children.append(navigator)
    }

    /// Tears every navigator down. Call when the sweep ends, however it ends: each one holds web
    /// views, and a book left open with four of them still alive is the memory profile that gets
    /// a reader's app killed in the background.
    public func dismantle() {
        for child in children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        children.removeAll()
        view.removeFromSuperview()
    }
}
