import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// One book's annotations as a Markdown document.
///
/// Ports `exportNotes.ts`'s `buildAnnotationsMarkdown`, which Android ports too: notes,
/// highlights and bookmarks in one document, **oldest first** -- their actual writing order,
/// which is the opposite of the panel's book order and deliberately so. A document of one's own
/// notes is a record of making them.
///
/// A note's `text` is itself Markdown and is embedded as written rather than escaped. That is the
/// one place in this app where a note's Markdown means anything at all: nothing renders it (see
/// the plan's finding 60), so this is what it is a convention *for*.
public enum AnnotationsMarkdown {

    public static func document(
        title: String,
        author: String?,
        notes: [StoredNote],
        highlights: [StoredHighlight] = [],
        bookmarks: [StoredBookmark] = []
    ) -> String {
        var header = "# \(title)\n"
        if let author, !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            header += "*by \(author)*\n"
        }

        var entries: [Entry] = []
        entries += notes.map {
            Entry(
                createdAt: $0.createdAt,
                kind: "Note",
                detail: nil,
                chapterTitle: $0.chapterTitle,
                quote: $0.highlightedText,
                body: $0.text
            )
        }
        entries += highlights.map {
            Entry(
                createdAt: $0.createdAt,
                kind: "Highlight",
                detail: $0.color,
                chapterTitle: $0.chapterTitle,
                quote: $0.highlightedText,
                body: nil
            )
        }
        entries += bookmarks.map {
            Entry(
                createdAt: $0.createdAt,
                kind: "Bookmark",
                detail: nil,
                chapterTitle: $0.chapterTitle,
                quote: $0.locator?["text"]?["highlight"]?.stringValue,
                body: nil
            )
        }

        guard !entries.isEmpty else {
            return "\(header)\n_No annotations yet._\n"
        }

        // Oldest first. Sorted stably by kind as a tiebreak so two annotations made in the same
        // millisecond -- which a fractional website timestamp makes less likely but a round
        // Android one does not -- do not reorder between two exports of the same book.
        entries.sort {
            $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : $0.kind < $1.kind
        }

        var counts: [String: Int] = [:]
        let sections = entries.map { entry -> String in
            let number = (counts[entry.kind] ?? 0) + 1
            counts[entry.kind] = number

            var parts: [String] = []
            let detail = entry.detail.map { " (\($0))" } ?? ""
            parts.append("## \(entry.kind) \(number)\(detail) \u{2014} \(timestamp(entry.createdAt))")
            if let chapterTitle = entry.chapterTitle { parts.append("*\(chapterTitle)*") }
            if let quote = entry.quote { parts.append("> \(quote)") }
            if let body = entry.body { parts.append(body) }
            return parts.joined(separator: "\n\n")
        }

        return "\(header)\n\(sections.joined(separator: "\n\n---\n\n"))\n"
    }

    /// Keeps the filename safe for a filesystem without mangling the title past recognition.
    public static func filename(for title: String) -> String {
        let stripped = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[\\\\/:*?\"<>|]+", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return "\(stripped.isEmpty ? "Untitled" : stripped) - Annotations.md"
    }

    private struct Entry {
        let createdAt: Double
        let kind: String
        let detail: String?
        let chapterTitle: String?
        let quote: String?
        let body: String?
    }

    /// The website's `SimpleDateFormat("MMM d, yyyy h:mm a")`, which Android matches and this
    /// does too -- the document is the one artefact a reader might compare across clients
    /// line by line.
    private static func timestamp(_ epochMillis: Double) -> String {
        formatter.string(from: Millis.date(Int64(epochMillis)))
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy h:mm a"
        return formatter
    }()
}

// MARK: - Sharing

/// The document as something the share sheet can hand to Files, Mail or anything else.
///
/// A `Transferable` rather than a `ShareLink(item: URL)` over a file written in advance: the file
/// is only written if the reader actually shares it, which keeps a screen that merely *offers* the
/// export from writing one every time it is drawn.
///
/// Exported as plain text with a `.md` name. There is a registered Markdown type
/// (`net.daringfireball.markdown`), but declaring it means every receiving app has to claim it,
/// and a notes export that cannot be opened by Mail is worse than one that arrives as text.
public struct AnnotationsDocument: Transferable, Sendable {

    public let filename: String
    public let markdown: String

    public init(filename: String, markdown: String) {
        self.filename = filename
        self.markdown = markdown
    }

    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { document in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(document.filename)
            try document.markdown.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
