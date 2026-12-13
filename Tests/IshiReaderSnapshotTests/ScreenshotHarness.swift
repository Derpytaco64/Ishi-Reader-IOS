import XCTest
import SwiftUI
import UIKit
// For the app's accent, which every capture is drawn with -- see `render`. The rest of this file
// is app-agnostic, but a picture of this app in colours this app never uses is not worth having.
@testable import IshiReader

/// Renders SwiftUI views to PNG files on disk.
///
/// This exists because the project is authored on Windows with no Mac: there is no Simulator to
/// look at and no SwiftUI preview canvas. CI runs these, uploads `__Screenshots__/` as a workflow
/// artifact, and that download is the only way to actually see the UI. See PORT_PLAN.md
/// ("Replacing the Mac").
///
/// It is a *generator*, not a regression test -- it does not compare against committed baselines,
/// so an intentional UI change never breaks CI. It does, however, fail loudly when a render is
/// not a picture of the app, because a harness that quietly produces plausible-looking rubbish is
/// worse than having no screenshots at all. Both ways that has happened are now guarded:
///
/// 1. The first harness used `UIWindow.drawHierarchy` and wrote blank white PNGs while CI went
///    green. Hence the flatness check.
/// 2. The second used `ImageRenderer`, which cannot host the UIKit-backed views SwiftUI builds
///    `NavigationStack` and `List` from. UIKit substitutes a yellow field with a red no-entry
///    sign -- about fifty distinct colours once antialiased, so the flatness check passed it.
///    Every Phase 2 screen was recorded as "rendered" when 176 of the 228 images were the same
///    picture of that placeholder. Hence `placeholderShare`, and hence rendering through a real
///    window again, properly this time.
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

        /// An iPad in portrait is regular in both axes, which is what makes the adaptive grids and
        /// the form layouts differ there. A window built here has no scene traits worth
        /// inheriting, so saying so explicitly is the only way these are not all phones.
        var sizeClasses: (horizontal: UIUserInterfaceSizeClass, vertical: UIUserInterfaceSizeClass) {
            self == .pad ? (.regular, .regular) : (.compact, .regular)
        }

        /// The notch, the Dynamic Island and the home indicator, in points.
        ///
        /// Declared here because the window this harness builds does not have them: it is sized
        /// to a device that is not the one the simulator is running, so whatever safe area it
        /// inherits describes the host, not the layout being checked. Until this existed every
        /// screenshot was drawn with a zero inset, which quietly made the top ~59pt of every
        /// phone screen unreviewable -- a bar flush to the frame here would be under the clock on
        /// a real phone, and nothing in the picture said so.
        var safeAreaInsets: UIEdgeInsets {
            switch self {
            // Dynamic Island, and the home indicator below it.
            case .phone: return UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
            // A hardware home button: a plain status bar, nothing at the bottom.
            case .phoneSmall: return UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)
            case .pad: return UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
            }
        }
    }

    enum Appearance: String, CaseIterable {
        case dark, light

        var interfaceStyle: UIUserInterfaceStyle {
            self == .dark ? .dark : .light
        }

        var colorScheme: ColorScheme {
            self == .dark ? .dark : .light
        }
    }

    /// Writes one PNG per device × appearance into `__Screenshots__/`, beside the calling test
    /// file. The simulator shares the host filesystem, so deriving the output directory from
    /// `#filePath` avoids plumbing an environment variable through xcodebuild.
    @MainActor
    static func capture<V: View>(
        _ view: V,
        named name: String,
        devices: [Device] = [.phone],
        appearances: [Appearance] = Appearance.allCases,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let directory = outputDirectory(for: file)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for device in devices {
            for appearance in appearances {
                let label = "\(name) [\(device.rawValue)/\(appearance.rawValue)]"

                let image = try XCTUnwrap(
                    render(view, device: device, appearance: appearance),
                    "produced no image for \(label)",
                    file: file, line: line
                )
                if let problem = problem(with: image) {
                    XCTFail("\(label) \(problem)", file: file, line: line)
                }

                let data = try XCTUnwrap(image.pngData(), "PNG encoding failed for \(label)",
                                         file: file, line: line)
                let url = directory.appendingPathComponent(
                    "\(name)_\(device.rawValue)_\(appearance.rawValue).png"
                )
                try data.write(to: url)
            }
        }
    }

    private static func outputDirectory(for file: StaticString) -> URL {
        URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent()
            .appendingPathComponent("__Screenshots__")
    }

    // MARK: - Rendering

    /// Hosts the view in a real `UIWindow` and draws that.
    ///
    /// `ImageRenderer` is the obvious tool and the wrong one: it renders SwiftUI's own drawing
    /// directly, with no UIKit host, so anything SwiftUI implements by wrapping a UIKit controller
    /// -- `NavigationStack`, `List`, `TabView`, the searchable bar -- is replaced by the
    /// unsupported-content placeholder. That is most of this app's screens.
    ///
    /// Two draw paths, tried in that order. `drawHierarchy(afterScreenUpdates:)` goes through the
    /// render server and is the only one that draws materials and blurs faithfully, but it
    /// composites against the simulator's actual display, so a window larger than that display
    /// (the iPad size, on an iPhone simulator) can come back clipped or empty. `layer.render` has
    /// no screen involvement and no such limit, at the cost of flattening visual-effect views.
    /// Taking the first result that passes the same checks the caller asserts on uses the
    /// faithful path wherever it works and the honest one wherever it does not.
    @MainActor
    private static func render<V: View>(_ view: V, device: Device, appearance: Appearance) -> UIImage? {
        let size = device.size
        let bounds = CGRect(origin: .zero, size: size)

        let controller = UIHostingController(
            // **No `.frame(width:height:)` here, deliberately.** Pinning the root to the device
            // size is the same thing as telling it to ignore the safe area: the content fills the
            // window edge to edge and `additionalSafeAreaInsets` below reaches it only as an
            // environment value. A `NavigationStack` reads that and insets its own bar, which is
            // why every sheet looked right -- but an ordinary `VStack` does not, so the reader's
            // chrome was drawn under the Dynamic Island in every capture for five slices. The
            // hosting controller sizes the root to its own safe area instead, exactly as a device
            // does, and a subtree that really does want the full screen still says so itself.
            rootView: view
                // Belt and braces with the window's own style, so a view reading `colorScheme`
                // from the environment and one reading the trait collection agree.
                .environment(\.colorScheme, appearance.colorScheme)
                // The app tints its whole hierarchy with the reader's accent, and until this was
                // here no screenshot did: every toggle, slider and link in every capture was
                // drawn in SwiftUI's default blue and green, which is a colour the app never
                // shows. Applied outermost, so a screen that sets its own accent -- the settings
                // screen, which exists to vary it -- still overrides this from the inside.
                .tint(IshiTheme.accent(AppSettings().accentColor))
        )
        controller.view.frame = bounds
        controller.overrideUserInterfaceStyle = appearance.interfaceStyle
        controller.traitOverrides.horizontalSizeClass = device.sizeClasses.horizontal
        controller.traitOverrides.verticalSizeClass = device.sizeClasses.vertical

        let window = makeWindow(bounds: bounds)
        window.overrideUserInterfaceStyle = appearance.interfaceStyle
        window.rootViewController = controller
        window.isHidden = false
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        // UIKit-backed content does not finish laying out inside `layoutIfNeeded`: a list's cells
        // and a navigation bar's title are produced on a later turn of the run loop. Without this
        // the window is correctly sized and empty.
        // Only the shortfall, so a host window that *does* report insets is not counted twice.
        let wanted = device.safeAreaInsets
        let inherited = window.safeAreaInsets
        controller.additionalSafeAreaInsets = UIEdgeInsets(
            top: max(0, wanted.top - inherited.top),
            left: max(0, wanted.left - inherited.left),
            bottom: max(0, wanted.bottom - inherited.bottom),
            right: max(0, wanted.right - inherited.right)
        )

        UIView.setAnimationsEnabled(false)
        window.setNeedsLayout()
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        UIView.setAnimationsEnabled(true)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 2 // legible artifacts without tripling their size
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        let composited = renderer.image { _ in
            // Its Bool result only reports that the request was made, not that anything landed in
            // the context, so the image itself is what gets judged below.
            _ = window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        if problem(with: composited) == nil { return composited }

        return renderer.image { context in
            window.layer.render(in: context.cgContext)
        }
    }

    /// Attached to the running app's scene where there is one, so the window inherits a real
    /// environment rather than being an orphan UIKit declines to draw.
    @MainActor
    private static func makeWindow(bounds: CGRect) -> UIWindow {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first

        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: bounds)
        window.frame = bounds
        // Shows through wherever the content does not reach -- the safe-area strips of a screen
        // whose background stops at them. That is what a device shows there too, and leaving it
        // unset renders those strips black, which looks like a layout fault rather than a notch.
        window.backgroundColor = .systemBackground
        return window
    }

    // MARK: - Is this a picture of the app?

    /// Nil when the image looks like a screen, otherwise what is wrong with it.
    private static func problem(with image: UIImage) -> String? {
        guard let sample = Sample(image) else { return "could not be read back as a bitmap" }

        if sample.distinctColours <= 2 {
            return "rendered blank (\(sample.distinctColours) distinct colour(s)) -- the view "
                + "produced no visible content, not a styling problem"
        }
        if sample.placeholderShare > 0.4 {
            return "is UIKit's unsupported-content placeholder (a yellow field behind a red "
                + "no-entry sign) over \(Int(sample.placeholderShare * 100))% of the frame -- the "
                + "view could not be hosted in this context, so none of the app was drawn"
        }
        return nil
    }

    /// A strided read of an image's pixels. Exact values do not matter, only whether there is more
    /// than a flat fill and whether most of the frame is the one colour that means "not drawn".
    private struct Sample {
        /// `systemYellow`, the field UIKit fills when it cannot snapshot a view's content.
        private static let placeholderField: (r: UInt8, g: UInt8, b: UInt8) = (255, 204, 0)

        let distinctColours: Int
        let placeholderShare: Double

        init?(_ image: UIImage, stride sampleStride: Int = 16) {
            guard let cg = image.cgImage else { return nil }
            let width = cg.width, height = cg.height
            let bytesPerPixel = 4
            let bytesPerRow = width * bytesPerPixel
            var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)

            let drawn: Bool = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress,
                    width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }

            var seen = Set<UInt32>()
            var sampled = 0
            var placeholder = 0
            for y in Swift.stride(from: 0, to: height, by: sampleStride) {
                for x in Swift.stride(from: 0, to: width, by: sampleStride) {
                    let offset = y * bytesPerRow + x * bytesPerPixel
                    let red = pixels[offset], green = pixels[offset + 1], blue = pixels[offset + 2]
                    sampled += 1
                    if Self.isPlaceholderField(red, green, blue) { placeholder += 1 }
                    // Capped: past this the image is plainly not a flat fill, and the set is only
                    // ever asked whether it is tiny.
                    if seen.count <= 64 {
                        seen.insert(
                            (UInt32(red) << 24) | (UInt32(green) << 16) | (UInt32(blue) << 8)
                                | UInt32(pixels[offset + 3])
                        )
                    }
                }
            }
            distinctColours = seen.count
            placeholderShare = sampled == 0 ? 0 : Double(placeholder) / Double(sampled)
        }

        /// Tolerant by a few levels for antialiasing and colour-space rounding, but far tighter
        /// than any background this app uses -- the gold accent tints text and controls, it is
        /// never a full-bleed fill.
        private static func isPlaceholderField(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
            func near(_ value: UInt8, _ target: UInt8) -> Bool {
                abs(Int(value) - Int(target)) <= 3
            }
            return near(red, placeholderField.r)
                && near(green, placeholderField.g)
                && near(blue, placeholderField.b)
        }
    }
}
