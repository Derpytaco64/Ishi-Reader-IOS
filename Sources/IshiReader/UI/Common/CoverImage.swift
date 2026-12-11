import SwiftUI

/// A book cover, with the placeholder it falls back to.
///
/// Shared by the grid card, the series fan and the detail screen so they cannot drift apart. The
/// placeholder is also the *offline* state, not only an error one: a self-hosted instance's
/// covers are unreachable the moment the phone leaves the house, so a missing cover is routine.
///
/// Fills its frame rather than fitting it, so callers control the shape by setting an aspect
/// ratio on the outside -- a square audiobook cover and a portrait jacket are both just a frame.
public struct CoverImage: View {

    private let url: URL?
    private let title: String
    private let isAudiobook: Bool

    public init(url: URL?, title: String, isAudiobook: Bool = false) {
        self.url = url
        self.title = title
        self.isAudiobook = isAudiobook
    }

    public var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(contentMode: .fill)
            case .failure:
                placeholder(systemImage: isAudiobook ? "headphones" : "book.closed")
            default:
                // No URL at all lands here too, which is the common case offline and for a book
                // whose cover the server has not generated yet.
                placeholder(systemImage: url == nil ? (isAudiobook ? "headphones" : "book.closed") : nil)
            }
        }
        .clipped()
        .accessibilityLabel(title)
    }

    private func placeholder(systemImage: String?) -> some View {
        ZStack {
            IshiTheme.surfaceVariant
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(IshiTheme.onSurfaceVariant.opacity(0.6))
            }
        }
    }
}
