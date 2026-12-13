import Foundation

/// A response body that was streamed to a file, plus the three headers that say what it is.
///
/// `/api/books/download` is the only route that answers with bytes rather than JSON, and the
/// caller has to name the file it just received: Readium sniffs a local asset's format partly
/// from its extension, so saving an EPUB as `<hash>` with no suffix at all makes opening it
/// needlessly fragile. The server sends everything needed for that, and nothing else does --
/// hence a value with exactly these fields rather than handing back the whole `URLResponse`.
public struct DownloadedFile: Sendable {

    /// A temporary location owned by `URLSession`. It must be moved before the next download, and
    /// is removed when the enclosing autorelease scope ends if it is not.
    public let url: URL

    /// `Content-Disposition`'s filename, percent-decoded, when the server sent one.
    public let filename: String?

    /// `Content-Type` with any parameters stripped, lowercased.
    public let contentType: String?

    /// `Content-Length`, when the server sent one. Lets the caller tell a complete transfer from
    /// a truncated one before it treats the file as a usable book.
    public let expectedBytes: Int64?

    init(url: URL, response: URLResponse) {
        let http = response as? HTTPURLResponse
        self.url = url
        self.filename = Self.parsedFilename(
            fromDisposition: http?.value(forHTTPHeaderField: "Content-Disposition")
        )
        self.contentType = Self.mediaType(from: http?.value(forHTTPHeaderField: "Content-Type"))
        // The header itself rather than `expectedContentLength`, which is also -1 for a chunked
        // response and is derived rather than sent -- and this value decides whether a file is
        // trusted as a whole book, so it should be the thing the server actually said.
        self.expectedBytes = Self.byteCount(from: http?.value(forHTTPHeaderField: "Content-Length"))
    }

    // MARK: - Header parsing

    /// The quoted filename out of a `Content-Disposition`, percent-decoded.
    ///
    /// Ishi-Read sends `attachment; filename="<encodeURIComponent(basename)>"`, so the whole name
    /// arrives percent-encoded -- a space is `%20`, and a `#` or `&` in a title would otherwise
    /// end the value early for anything parsing this loosely. Decoding is therefore not optional.
    ///
    /// RFC 5987's `filename*=UTF-8''...` form is deliberately not handled: this is a parser for
    /// one known server, which does not send it, and guessing at a form that cannot be exercised
    /// here would be untested code on the path that decides a book's extension.
    static func parsedFilename(fromDisposition header: String?) -> String? {
        guard let header, let start = header.range(of: "filename=\"") else { return nil }
        let rest = header[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }

        let raw = String(rest[..<end])
        guard !raw.isEmpty else { return nil }
        // A name that is not valid percent-encoding is far likelier to be a literal name with a
        // stray `%` in it than a mistake worth discarding.
        return raw.removingPercentEncoding ?? raw
    }

    /// A `Content-Length`, or nil for anything that is not a whole non-negative number. A
    /// negative length is nonsense that would make every download look truncated.
    static func byteCount(from header: String?) -> Int64? {
        guard let header, let value = Int64(header.trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        return value >= 0 ? value : nil
    }

    /// `"application/epub+zip; charset=utf-8"` -> `"application/epub+zip"`.
    static func mediaType(from header: String?) -> String? {
        guard let header else { return nil }
        let type = header
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        return type.isEmpty ? nil : type
    }
}
