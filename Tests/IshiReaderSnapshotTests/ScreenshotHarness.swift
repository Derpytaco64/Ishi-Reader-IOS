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
/// It is a *generator*, not a regression test -- it does not compare against committed baselines,
/// so an intentional UI change never breaks CI. It does, however, fail loudly on a blank render.
/// The first version of this harness used `UIWindow.drawHierarchy` and silently produced blank
/// white PNGs while CI reported success, which is worse than having no screenshots at all.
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
                    render(view, size: device.size, appearance: appearance),
                    "ImageRenderer produced no image for \(label)",
                    file: file, line: line
                )

                // The guard that matters. A flat image means the view rendered as nothing, and
                // without it CI goes green while every artifact is a blank rectangle.
                let colours = distinctColourCount(image)
                XCTAssertGreaterThan(
                    colours, 2,
                    "\(label) rendered blank (\(colours) distinct colour(s)) -- the view produced "
                    + "no visible content, not a styling problem",
                    file: file, line: line
                )

                let data = try XCTUnwrap(image.pngData(), "PNG encoding failed for \(label)",
                                         file: file, line: line)
                let url = directory.appendingPathComponent(
                    "\(name)_\(device.rawValue)_\(appearance.rawValue).png"
                )
                try data.write(to: url)
                print("[screenshot] \(url.lastPathComponent) — \(data.count) bytes, \(colours)+ colours")
            }
        }
    }

    private static func outputDirectory(for file: StaticString) -> URL {
        URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent()
            .appendingPathComponent("__Screenshots__")
    }

    /// `ImageRenderer` rather than a UIWindow: it renders SwiftUI content directly with no window,
    /// no scene and no screen involved, which is what makes rendering three device sizes from one
    /// simulator possible. The trade-off is that it does not render `UIViewRepresentable` content
    /// faithfully -- when the Readium navigator arrives in Phase 3, that screen will need a
    /// window-based path of its own.
    @MainActor
    private static func render<V: View>(_ view: V, size: CGSize, appearance: Appearance) -> UIImage? {
        let content = view
            .frame(width: size.width, height: size.height)
            // `.preferredColorScheme` is a window-level modifier and has no effect here, so the
            // scheme has to be forced through the environment instead.
            .environment(\.colorScheme, appearance.colorScheme)

        let renderer = ImageRenderer(content: content)
        renderer.scale = 2 // legible artifacts without tripling their size
        renderer.proposedSize = ProposedViewSize(size)
        return renderer.uiImage
    }

    /// Cheap blankness probe: how many distinct pixel values appear in a strided sample. Exact
    /// values do not matter, only that there is more than a flat fill. Bails out early once the
    /// image is obviously non-trivial.
    private static func distinctColourCount(_ image: UIImage, stride sampleStride: Int = 16) -> Int {
        guard let cg = image.cgImage else { return 0 }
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
        guard drawn else { return 0 }

        var seen = Set<UInt32>()
        for y in Swift.stride(from: 0, to: height, by: sampleStride) {
            for x in Swift.stride(from: 0, to: width, by: sampleStride) {
                let offset = y * bytesPerRow + x * bytesPerPixel
                let value = (UInt32(pixels[offset]) << 24)
                    | (UInt32(pixels[offset + 1]) << 16)
                    | (UInt32(pixels[offset + 2]) << 8)
                    | UInt32(pixels[offset + 3])
                seen.insert(value)
                if seen.count > 64 { return seen.count }
            }
        }
        return seen.count
    }
}
