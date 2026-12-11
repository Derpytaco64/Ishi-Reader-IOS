import Foundation
import os

/// The app's logging categories, replacing Timber on the Android side.
///
/// Worth having from the first commit rather than bolted on later: with no Mac in the loop there
/// is no debugger and no Xcode console, so a log line streamed off the device (Console.app, or
/// `idevicesyslog`) is one of the few ways to see what a build is actually doing. `os.Logger`
/// keeps that cheap -- messages are lazily formatted and skipped entirely when nothing is
/// listening.
///
/// Interpolated values are `private` by default in unified logging, redacting as `<private>` in
/// release builds. Anything deliberately readable has to say `privacy: .public`, which is the
/// right default for a self-hosted app whose logs may be pasted into a bug report: server URLs
/// and book titles stay out unless someone opts them in.
public enum Log {
    public static let network = Logger(subsystem: subsystem, category: "network")
    public static let database = Logger(subsystem: subsystem, category: "database")
    public static let session = Logger(subsystem: subsystem, category: "session")
    public static let reader = Logger(subsystem: subsystem, category: "reader")
    public static let sync = Logger(subsystem: subsystem, category: "sync")
    public static let stats = Logger(subsystem: subsystem, category: "stats")

    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.ishireader.app"
}
