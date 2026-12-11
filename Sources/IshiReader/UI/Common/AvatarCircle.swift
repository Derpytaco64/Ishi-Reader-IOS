import SwiftUI

/// An account's picture, or a circle with its initial.
///
/// Mirrors the website's own `AvatarCircle`, including the fallback: most accounts on a
/// self-hosted instance never upload a picture, so the initial is the common case rather than the
/// error case and has to look deliberate.
public struct AvatarCircle: View {
    private let name: String
    private let url: URL?
    private let diameter: CGFloat

    public init(name: String, url: URL?, diameter: CGFloat) {
        self.name = name
        self.url = url
        self.diameter = diameter
    }

    public var body: some View {
        ZStack {
            Circle().fill(IshiTheme.accentContainer)

            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        // Also covers failure, which is common enough to not be an error state:
                        // an avatar on a LAN instance is unreachable the moment you leave the
                        // house, and an initial is a better answer than a broken-image glyph.
                        initial
                    }
                }
            } else {
                initial
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(IshiTheme.outline, lineWidth: 1))
    }

    private var initial: some View {
        Text(String(name.prefix(1)).uppercased())
            // Scaled to the circle so one view works for the 40pt top-bar avatar and the 96pt
            // login one without a second set of sizes.
            .font(.system(size: diameter * 0.4, weight: .semibold))
            .foregroundStyle(IshiTheme.onAccentContainer)
    }
}

#Preview {
    HStack(spacing: 16) {
        AvatarCircle(name: "Guest", url: nil, diameter: 40)
        AvatarCircle(name: "Test User 17", url: nil, diameter: 72)
        AvatarCircle(name: "", url: nil, diameter: 96)
    }
    .padding()
}
