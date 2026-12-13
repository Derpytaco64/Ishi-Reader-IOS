import Foundation
import UIKit
import ReadiumNavigator
import ReadiumShared

/// Where a sweep's measurers come from, and the size they measure at.
///
/// The second seam in this feature, for the same reason as the first. ``ResourceMeasuring`` put
/// one rendered resource behind a protocol so the sweep's own logic could be tested; this puts
/// the *staging* behind one so the logic that decides whether to sweep at all can be too. That
/// logic -- which fingerprint is current, whether the cache already answers it, what to do when a
/// newer one supersedes a sweep in flight -- is where a bug would be invisible and permanent, and
/// it needs no web views to exercise.
@MainActor
public protocol SweepStaging: AnyObject {

    /// The reading area a sweep must measure against, or nil while nothing is laid out yet.
    ///
    /// The viewport size is itself a layout input, so this is both what the measurers are sized
    /// to and part of the cache fingerprint. Nil means "not yet": asking before the navigator has
    /// a frame would fingerprint a zero-sized screen and cache the answer under it.
    var contentSize: CGSize? { get }

    /// Builds up to `count` measurers, to be used with `preferences`. Fewer is fine; zero means
    /// a sweep cannot run.
    ///
    /// The preferences are a parameter rather than something the staging was built with because
    /// they change while the book is open, and a measurement taken with the wrong ones is the
    /// worst kind of wrong: it is a plausible number, cached as though it were right. Passing
    /// them per sweep makes that impossible to forget.
    func makeMeasurers(count: Int, preferences: EPUBPreferences) -> [any ResourceMeasuring]

    /// Tears every measurer down. Called however a sweep ends, cancellation included.
    func dismantle()
}

/// Staging backed by real hidden navigators, hosted inside the reading navigator.
///
/// The reading navigator is the host because it is a `UIViewController` that is in a window
/// whenever the reader is looking at it, and nothing renders outside a window -- see
/// ``SweepContainer``. It also gives the one size that matters for free: its own laid-out bounds.
@MainActor
public final class NavigatorSweepStaging: SweepStaging {

    private let publication: Publication
    private weak var host: EPUBNavigatorViewController?

    private var container: SweepContainer?
    /// What the measurers currently held were built with, so a change can be noticed.
    private var builtWith: EPUBPreferences?
    /// Held, not just handed out: `EPUBNavigatorViewController.delegate` is weak, and each
    /// measurer makes itself its navigator's delegate.
    private var measurers: [NavigatorResourceMeasurer] = []

    public init(publication: Publication, host: EPUBNavigatorViewController) {
        self.publication = publication
        self.host = host
    }

    public var contentSize: CGSize? {
        guard let host else { return nil }
        let size = host.view.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        return size
    }

    public func makeMeasurers(count: Int, preferences: EPUBPreferences) -> [any ResourceMeasuring] {
        guard let host, let size = contentSize, count > 0 else { return [] }

        // Anything built for different preferences would measure the layout the reader *was*
        // looking at. In practice the caller dismantles after every sweep, so this is usually
        // dismantling nothing -- it is here because the alternative, if that ever stopped being
        // true, is a wrong page count cached as a right one.
        if let builtWith, builtWith != preferences {
            dismantle()
        }
        builtWith = preferences

        let container = self.container ?? SweepContainer(host: host, size: size)
        self.container = container

        while measurers.count < count {
            do {
                let navigator = try EPUBNavigatorViewController(
                    publication: publication,
                    initialLocation: nil,
                    config: EPUBNavigatorViewController.Configuration(preferences: preferences)
                )
                container.add(navigator)
                measurers.append(NavigatorResourceMeasurer(navigator: navigator))
            } catch {
                // One that could not be built is not fatal: the sweep simply runs on however many
                // did. It only becomes a failure at zero, which the caller checks.
                Log.reader.error("a sweep navigator could not be built: \(String(describing: error), privacy: .public)")
                break
            }
        }

        return Array(measurers.prefix(count))
    }

    public func dismantle() {
        measurers.removeAll()
        builtWith = nil
        container?.dismantle()
        container = nil
    }

    /// How many measurers to ask for on this device.
    ///
    /// Scaled by memory rather than by core count alone, because what breaks on a small device is
    /// memory, not throughput: every measurer is a `WKWebView` holding a rendered resource, and
    /// iOS answers memory pressure by killing the app outright rather than by slowing it down.
    /// Half the cores is the other bound -- there is no point running more measurement work than
    /// there are cores left to keep the page the reader is actually looking at responsive.
    ///
    /// Android scales by `ActivityManager.memoryClass` and bails to one on `isLowRamDevice`. iOS
    /// exposes neither, so this reads physical memory directly. The smallest device that runs
    /// iOS 17 has 3GB, so the one-measurer branch should never be taken -- it is there because a
    /// number read from the system deserves a floor rather than an assumption.
    public static var recommendedMeasurerCount: Int {
        let gigabyte = 1024.0 * 1024 * 1024
        let memory = Double(ProcessInfo.processInfo.physicalMemory) / gigabyte
        let byMemory: Int
        switch memory {
        case ..<3: byMemory = 1
        case ..<4: byMemory = 2
        case ..<6: byMemory = 3
        default: byMemory = 4
        }
        let byCores = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
        return min(PageCountSweeper.maxMeasurers, byMemory, byCores)
    }
}
