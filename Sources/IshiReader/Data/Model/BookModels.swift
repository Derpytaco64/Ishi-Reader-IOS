import Foundation

public struct BookSeries: Codable, Hashable, Sendable {
    public let name: String
    public let position: Double?

    public init(name: String, position: Double? = nil) {
        self.name = name
        self.position = position
    }

    enum CodingKeys: String, CodingKey { case name, position }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        position = try container.optional(.position)
    }
}

/// One library entry as /api/books returns it. Ports Models.kt's `Book` field for field.
///
/// `title`, `author`, `cover` and `url` are the only truly required fields -- the server always
/// resolves those from the manifest, falling back to placeholders. Everything else is metadata
/// that may simply not exist for a given file, and the server omits rather than nulls some of it
/// (`rendition` is absent entirely on a plain EPUB, see Tests/Fixtures/books.json), so the two
/// cases have to be interchangeable here.
public struct Book: Codable, Hashable, Sendable, Identifiable {
    public let title: String
    public let subtitle: String?
    public let author: String
    /// Contributor names read straight off the audiobook file's own MP4 tags (the composer atom,
    /// the established audiobook-tagging convention) -- see extractAudiobookMetadata server-side,
    /// since the bundled Go Readium server's M4B manifest support surfaces no narrator field.
    /// Always empty for non-audiobooks.
    public let narrators: [String]
    public let cover: String
    /// `/read/manifest/<percent-encoded manifest URL>` -- a route for the *website's* reader, not
    /// the manifest itself. Use `manifestURL` to get the thing Readium and the userdata routes
    /// actually want.
    public let url: String
    /// "Audiobook", "Comic", or absent. The only two values api/books/route.ts ever sets.
    public let rendition: String?
    public let isAudiobook: Bool
    public let addedAt: Double?
    public let lastReadAt: Double?
    public let series: BookSeries?
    public let description: String?
    public let publisher: String?
    public let published: String?
    public let modified: String?
    public let language: String?
    public let tags: [String]
    public let isbn: String?
    public let asin: String?
    public let calibreId: String?
    public let uuid: String?
    public let fileSize: String?
    /// RWPM metadata.duration in seconds -- only ever populated for audiobooks, straight off the
    /// manifest rather than a file-tag fallback.
    public let duration: Double?

    /// `url` is the library's own primary key: it embeds the manifest URL, which is what every
    /// userdata route hashes to locate this book's stored data.
    public var id: String { url }

    public init(
        title: String,
        subtitle: String? = nil,
        author: String,
        narrators: [String] = [],
        cover: String,
        url: String,
        rendition: String? = nil,
        isAudiobook: Bool = false,
        addedAt: Double? = nil,
        lastReadAt: Double? = nil,
        series: BookSeries? = nil,
        description: String? = nil,
        publisher: String? = nil,
        published: String? = nil,
        modified: String? = nil,
        language: String? = nil,
        tags: [String] = [],
        isbn: String? = nil,
        asin: String? = nil,
        calibreId: String? = nil,
        uuid: String? = nil,
        fileSize: String? = nil,
        duration: Double? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.author = author
        self.narrators = narrators
        self.cover = cover
        self.url = url
        self.rendition = rendition
        self.isAudiobook = isAudiobook
        self.addedAt = addedAt
        self.lastReadAt = lastReadAt
        self.series = series
        self.description = description
        self.publisher = publisher
        self.published = published
        self.modified = modified
        self.language = language
        self.tags = tags
        self.isbn = isbn
        self.asin = asin
        self.calibreId = calibreId
        self.uuid = uuid
        self.fileSize = fileSize
        self.duration = duration
    }

    enum CodingKeys: String, CodingKey {
        case title, subtitle, author, narrators, cover, url, rendition, isAudiobook
        case addedAt, lastReadAt, series, description, publisher, published, modified
        case language, tags, isbn, asin, calibreId, uuid, fileSize, duration
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.optional(.subtitle)
        author = try container.decode(String.self, forKey: .author)
        narrators = try container.value(.narrators, or: [])
        cover = try container.decode(String.self, forKey: .cover)
        url = try container.decode(String.self, forKey: .url)
        rendition = try container.optional(.rendition)
        isAudiobook = try container.value(.isAudiobook, or: false)
        addedAt = try container.optional(.addedAt)
        lastReadAt = try container.optional(.lastReadAt)
        series = try container.optional(.series)
        description = try container.optional(.description)
        publisher = try container.optional(.publisher)
        published = try container.optional(.published)
        modified = try container.optional(.modified)
        language = try container.optional(.language)
        tags = try container.value(.tags, or: [])
        isbn = try container.optional(.isbn)
        asin = try container.optional(.asin)
        calibreId = try container.optional(.calibreId)
        uuid = try container.optional(.uuid)
        fileSize = try container.optional(.fileSize)
        duration = try container.optional(.duration)
    }
}

public struct BooksResponse: Codable, Hashable, Sendable {
    public let books: [Book]

    public init(books: [Book] = []) { self.books = books }

    enum CodingKeys: String, CodingKey { case books }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        books = try container.value(.books, or: [])
    }
}

/// /api/books' DELETE response -- how many entries were in the server's in-memory manifest cache
/// (title/author/cover resolution, keyed by content fingerprint) before it was cleared.
public struct ClearedManifestCacheResponse: Codable, Hashable, Sendable {
    public let clearedCount: Int

    public init(clearedCount: Int = 0) { self.clearedCount = clearedCount }

    enum CodingKeys: String, CodingKey { case clearedCount }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clearedCount = try container.value(.clearedCount, or: 0)
    }
}

// MARK: - Derived values

public extension Book {
    /// The absolute URL of the underlying Readium Web Publication Server manifest.json, which is
    /// what both the Readium navigator (to open the book) and every /api/userdata route (to key
    /// the stored data) need. Ports `BookExtensions.kt`'s `manifestUrl()`.
    ///
    /// One deliberate divergence from Android: Java's `URLDecoder.decode` also turns a literal
    /// `+` into a space, a holdover from form encoding that is wrong for a URL path. Foundation's
    /// `removingPercentEncoding` leaves `+` alone. No manifest URL in practice contains one, but
    /// where they differ this behaviour is the correct one, so the bug is not reproduced.
    var manifestURL: String {
        let prefix = "/read/manifest/"
        // Kotlin's substringAfter returns the whole receiver when the delimiter is absent; match
        // that rather than returning an empty string for an unexpected URL shape.
        guard let range = url.range(of: prefix) else { return url }
        let encoded = String(url[range.upperBound...])
        return encoded.removingPercentEncoding ?? encoded
    }

    /// Mirrors the website's `displayed.rendition === "Comic"`. A named check reads clearer at
    /// call sites than a bare string comparison.
    var isComic: Bool { rendition == "Comic" }

    /// Key used for library-prefs' `anilistLinks` map: a normalised series name where one exists
    /// (every volume of a series shares it, matching how AniList tracks a whole series as one
    /// media entry), falling back to this book's own manifest URL for a standalone book with no
    /// series metadata.
    var aniListSeriesKey: String {
        if let name = series?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name.lowercased()
        }
        return manifestURL
    }
}
