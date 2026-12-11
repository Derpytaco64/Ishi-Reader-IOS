import Foundation

// Highlights, bookmarks and notes, matching the server's own `annotationTypes.ts`:
//
//   StoredHighlight { id: string; locator: unknown; color: string; createdAt: number; chapterTitle?: string }
//   StoredBookmark  { id: string; locator: unknown; createdAt: number; chapterTitle?: string }
//   StoredNote      { id: string; locator: unknown; text: string; createdAt: number; updatedAt: number; chapterTitle?: string }
//
// `listStore.ts` validates nothing beyond a string `id`, so the client owns these shapes
// outright, and a round-trip against the live server confirmed items come back byte for byte as
// they were sent, fractional timestamps included. Two consequences:
//
//   * `locator` stays a `JSONValue`. The website writes Readium locator keys this client never
//     reads; a strict struct would silently drop them on the next save and lose the user's place.
//   * `createdAt` is a `Double` on the way *out* as well as in. 1765000222000.789 is a real
//     stored value; rounding it on a re-save would rewrite data this client did not create.
//
// `updatedAt` is optional even though the server's TypeScript declares it required: notes written
// before that field existed have none, and the Android client already tolerates that.

public struct StoredHighlight: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let locator: JSONValue?
    /// One of the website's five fixed swatches -- "yellow"/"green"/"blue"/"pink"/"purple" --
    /// stored as its id string, not a hex value.
    public let color: String
    public let createdAt: Double
    public let chapterTitle: String?

    public init(
        id: String,
        locator: JSONValue? = nil,
        color: String,
        createdAt: Double,
        chapterTitle: String? = nil
    ) {
        self.id = id
        self.locator = locator
        self.color = color
        self.createdAt = createdAt
        self.chapterTitle = chapterTitle
    }

    enum CodingKeys: String, CodingKey { case id, locator, color, createdAt, chapterTitle }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        locator = try container.optional(.locator)
        color = try container.decode(String.self, forKey: .color)
        createdAt = try container.decode(Double.self, forKey: .createdAt)
        chapterTitle = try container.optional(.chapterTitle)
    }
}

public struct StoredBookmark: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let locator: JSONValue?
    public let createdAt: Double
    public let chapterTitle: String?

    public init(
        id: String,
        locator: JSONValue? = nil,
        createdAt: Double,
        chapterTitle: String? = nil
    ) {
        self.id = id
        self.locator = locator
        self.createdAt = createdAt
        self.chapterTitle = chapterTitle
    }

    enum CodingKeys: String, CodingKey { case id, locator, createdAt, chapterTitle }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        locator = try container.optional(.locator)
        createdAt = try container.decode(Double.self, forKey: .createdAt)
        chapterTitle = try container.optional(.chapterTitle)
    }
}

public struct StoredNote: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let locator: JSONValue?
    /// The note body, Markdown as the user typed it. Stored and returned verbatim.
    public let text: String
    public let createdAt: Double
    public let updatedAt: Double?
    public let chapterTitle: String?

    public init(
        id: String,
        locator: JSONValue? = nil,
        text: String,
        createdAt: Double,
        updatedAt: Double? = nil,
        chapterTitle: String? = nil
    ) {
        self.id = id
        self.locator = locator
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.chapterTitle = chapterTitle
    }

    enum CodingKeys: String, CodingKey {
        case id, locator, text, createdAt, updatedAt, chapterTitle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        locator = try container.optional(.locator)
        text = try container.decode(String.self, forKey: .text)
        createdAt = try container.decode(Double.self, forKey: .createdAt)
        updatedAt = try container.optional(.updatedAt)
        chapterTitle = try container.optional(.chapterTitle)
    }
}

// MARK: - Responses

public struct HighlightsResponse: Codable, Hashable, Sendable {
    public let items: [StoredHighlight]

    public init(items: [StoredHighlight] = []) { self.items = items }

    enum CodingKeys: String, CodingKey { case items }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.value(.items, or: [])
    }
}

public struct BookmarksResponse: Codable, Hashable, Sendable {
    public let items: [StoredBookmark]

    public init(items: [StoredBookmark] = []) { self.items = items }

    enum CodingKeys: String, CodingKey { case items }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.value(.items, or: [])
    }
}

public struct NotesResponse: Codable, Hashable, Sendable {
    public let items: [StoredNote]

    public init(items: [StoredNote] = []) { self.items = items }

    enum CodingKeys: String, CodingKey { case items }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.value(.items, or: [])
    }
}

// MARK: - Upsert requests

// All three routes are upsert-by-id: the same POST saves a new item and an edit to an existing
// one. There is no separate PUT.

public struct HighlightUpsertRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let item: StoredHighlight

    public init(manifestUrl: String, item: StoredHighlight) {
        self.manifestUrl = manifestUrl
        self.item = item
    }
}

public struct BookmarkUpsertRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let item: StoredBookmark

    public init(manifestUrl: String, item: StoredBookmark) {
        self.manifestUrl = manifestUrl
        self.item = item
    }
}

public struct NoteUpsertRequest: Codable, Hashable, Sendable {
    public let manifestUrl: String
    public let item: StoredNote

    public init(manifestUrl: String, item: StoredNote) {
        self.manifestUrl = manifestUrl
        self.item = item
    }
}

// MARK: - Convenience

public extension StoredHighlight {
    /// The quoted passage the highlight covers, if the locator carried one. Used by the Markdown
    /// export and the annotations list.
    var highlightedText: String? { locator?["text"]?["highlight"]?.stringValue }
}

public extension StoredNote {
    /// The passage the note was attached to, if any -- a note can be anchored to a selection or
    /// to a bare position.
    var highlightedText: String? { locator?["text"]?["highlight"]?.stringValue }
}
