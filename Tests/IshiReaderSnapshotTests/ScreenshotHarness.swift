import XCTest
import SwiftUI
import UIKit

/// Renders SwiftUI views to PNG files on disk.
///
/// This exists because the project is authored on Windows with no Mac: there is no Simulator to
/// look at and no SwiftUI preview canvas. CI runs these, uploads `__Screenshots__/` as a workflow
/// artifact, and that download is the only way to actually see the UI. See PORT_PLAN.md
/// ("Replacing the Mac").
///
/// Deliberately a *generator*, not an assertion: nothing here can fail a build. Snapshot
/// regression testing (asserting against committed baselines) is a different job and a later
/// decision -- mixing the two would mean every intentional UI change breaks CI.
enum ScreenshotHarness {

    /// Logical sizes, in points. `TARGETED_DEVICE_FAMILY` is "1,2", so layouts need checking on a
    /// small phone and an iPad as well as the common case.
    enum Device: String, CaseIterable {
        case phone = "iPhone-393x852"        // iPhone 15/16 class
        case phoneSmall = "iPhoneSE-375x667" // smallest screen still on iOS 17
        case pad = "iPad-820x1180"           // iPad Air portrait

        var size: CGSize {
            switch self {
            case .phone: return CGSize(width: 393, height: 852)
            case .phoneSmall: return CGSize(width: 375, height: 667)
            case .pad: return CGSize(width: 820, height: 1180)
            }
        }
    }

    enum Appearance: String, CaseIterable {
        case dark, light

        var style: UIUserInterfaceStyle {
            self == .dark ? .dark : .light
        }
    }

    /// Writes one PNG per device × appearance combination into `__Screenshots__/`, sitting beside
    /// the calling test file. The simulator shares the host filesystem, so deriving the output
    /// directory from `#filePath` avoids plumbing an environment variable through xcodebuild.
    @MainActor
    static func capture<V: View>(
        _ view: V,
        named name: String,
        devices: [Device] = [.phone],
        appearances: [Appearance] = Appearance.allCases,
        file: StaticString = #filePath
    ) throws {
        let directory = outputDirectory(for: file)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for device in devices {
            for appearance in appearances {
                let image = render(view, size: device.size, style: appearance.style)
                let data = try XCTUnwrap(
                    image.pngData(),
                    "PNG encoding failed for \(name) [\(device.rawValue)/\(appearance.rawValue)]"
                )
                let url = directory.appendingPathComponent(
                    "\(name)_\(device.rawValue)_\(appearance.rawValue).png"
                )
                try data.write(to: url)
                // Printed so a CI log alone confirms what was produced, even if the artifact
                // upload step is what actually failed.
                print("[screenshot] \(url.lastPathComponent) (\(data.count) bytes)")
            }
        }
    }

    private static func outputDirectory(for file: StaticString) -> URL {
        URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent()
            .appendingPathComponent("__Screenshots__")
    }

    @MainActor
    private static func render<V: View>(_ view: V, size: CGSize, style: UIUserInterfaceStyle) -> UIImage {
        // An unparented UIWindow logs a "must have a non-nil windowScene" warning on modern iOS
        // but still renders correctly, and it keeps the frame under our control -- a scene-attached
        // window gets resized to the real screen, which would defeat the point of rendering at
        // several device sizes from one simulator.
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.backgroundColor = .black
        window.overrideUserInterfaceStyle = style

        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = style
        host.view.frame = window.bounds
        host.view.backgroundColor = .clear

        window.rootViewController = host
        window.makeKeyAndVisible()

        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        // SwiftUI settles some work asynchronously (async images, task modifiers, animations
        // reaching their resting state). Without a run-loop turn, the first frame can capture
        // half-laid-out content.
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2 // 2x keeps artifacts legible without tripling their size
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }
}
