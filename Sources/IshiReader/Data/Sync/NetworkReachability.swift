import Foundation
import Network

/// Turns a stream of network states into the only event the sync layer cares about: the moment
/// the network came back.
///
/// Separated from the monitor below because `NWPathMonitor` cannot be driven from a test and this
/// can. The rule it encodes is small and easy to get wrong in both directions -- firing on the
/// first update would double every foreground drain, and firing on every satisfied update would
/// drain on each Wi-Fi-to-cellular hop.
public struct ReachabilityTracker {

    private var wasSatisfied: Bool?

    public init() {}

    /// Returns true when this update is a restore: a network that was known to be down and is now
    /// up. The *first* update is never a restore -- the app has only just started watching, and
    /// whatever it found is the baseline, not a change. Foreground entry already drains.
    public mutating func update(isSatisfied: Bool) -> Bool {
        defer { wasSatisfied = isSatisfied }
        guard let wasSatisfied else { return false }
        return isSatisfied && !wasSatisfied
    }
}

/// Watches the network and calls back when it returns.
///
/// This is the trigger that makes "reading on a train" work: a tunnel breaks the connection, a
/// highlight is made in it and queued, and the push happens when the signal comes back rather
/// than whenever the reader next leaves and re-enters the app.
///
/// Android gets the equivalent for free from `NetworkType.CONNECTED` on each work request.
public final class NetworkReachability {

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.ishireader.reachability")
    private let onRestored: @Sendable () -> Void
    private var tracker = ReachabilityTracker()
    private var isRunning = false

    public init(onRestored: @escaping @Sendable () -> Void) {
        self.onRestored = onRestored
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            // Hops onto the monitor's own queue, which is where `pathUpdateHandler` already runs,
            // so `tracker` is only ever touched from there.
            if self.tracker.update(isSatisfied: path.status == .satisfied) {
                Log.sync.info("the network came back; draining")
                self.onRestored()
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
