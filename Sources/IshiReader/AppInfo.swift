import Foundation
import UIKit

/// Build and runtime facts surfaced in the UI. With no Mac, no Simulator and no debugger, the
/// installed app itself has to report what CI actually produced -- otherwise there is no way to
/// tell a stale SideStore install from a fresh one.
enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "?"
    }

    static var systemVersion: String {
        "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }

    /// Hardware identifier (`iPhone15,2`), not the marketing name -- `UIDevice.model` only ever
    /// returns "iPhone", which is useless for telling which device a build was tested on.
    static var deviceIdentifier: String {
        var info = utsname()
        uname(&info)
        let raw = withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return raw.isEmpty ? "unknown" : raw
    }

    /// True when running on a device rather than the Simulator, so a screenshot taken in CI is
    /// never mistaken for evidence that the IPA ran on real hardware.
    static var isPhysicalDevice: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }
}
