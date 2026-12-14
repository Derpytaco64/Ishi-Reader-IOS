import SwiftUI

/// Two book pickers and a confirmation, for when a metadata edit has split one book in two.
///
/// Ports `MigrateBookDataSheet`, which mirrors the website's own dialog step for step. The one
/// real divergence: Android lists every book in a 360dp scroll with a search field above it, and
/// this uses a `List` with `.searchable`, which is the same thing done the way iOS does it.
/// Internal, with the memberwise initialiser `@Bindable` gives it: nothing outside the module
/// presents this, and an explicit initialiser would have to reach past the property wrapper to
/// store the model.
struct MigrateBookDataSheet: View {

    let model: MigrateBookDataViewModel

    var body: some View {
        MigrateBookDataContent(model: model)
            // Every opening starts over. Resuming a half-finished choice is how the wrong book
            // gets overwritten, and this is the only screen where that is irreversible.
            .task { await model.start() }
    }
}

/// The rendering, with no loading of its own -- the same split `SettingsList` uses, and for a
/// sharper reason than it had. The harness hosts a view in a real `UIWindow`, so `.task` *does*
/// run, and the picture is taken while it is still running: every capture of this flow came back
/// as the spinner it shows for the first instant.
struct MigrateBookDataContent: View {

    @Bindable var model: MigrateBookDataViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appSettings) private var settings

    private var accent: Color { IshiTheme.accent(settings.accentColor) }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Migrate Book Data")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(model.step == .done ? "Close" : "Cancel") { dismiss() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoadingBooks {
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch model.step {
            case .source:
                if let source = model.source {
                    picked(
                        source,
                        summary: model.sourceSummary,
                        isLoading: model.isLoadingSourceSummary,
                        caption: "Moving this book's progress and annotations.",
                        onChange: model.changeSource,
                        onContinue: model.continueFromSource
                    )
                } else {
                    picker(
                        prompt: "Choose the book to migrate progress and annotations **from**.",
                        excluding: nil
                    ) { book in
                        Task { await model.pickSource(book) }
                    }
                }

            case .destination:
                if let destination = model.destination {
                    picked(
                        destination,
                        summary: model.destinationSummary,
                        isLoading: model.isLoadingDestinationSummary,
                        caption: "Everything this book has now will be replaced.",
                        onChange: model.changeDestination,
                        onContinue: model.continueFromDestination
                    )
                } else {
                    picker(
                        prompt: "Choose the book to migrate that data **to**.",
                        excluding: model.source
                    ) { book in
                        Task { await model.pickDestination(book) }
                    }
                }

            case .confirm:
                confirmation

            case .done:
                finished
            }
        }
    }

    // MARK: - Picking

    private func picker(
        prompt: LocalizedStringKey,
        excluding excluded: Book?,
        onPick: @escaping (Book) -> Void
    ) -> some View {
        let candidates = model.candidates(excluding: excluded)
        return List {
            Section {
                if candidates.isEmpty {
                    Text(model.books.isEmpty ? "No books in your library" : "No books match that")
                        .font(.subheadline)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                } else {
                    ForEach(candidates) { book in
                        Button { onPick(book) } label: { BookRow(book: book) }
                            .buttonStyle(.plain)
                    }
                }
            } header: {
                Text(prompt)
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurface)
                    .textCase(nil)
                    .padding(.bottom, 4)
            }
        }
        .searchable(text: $model.query, prompt: "Search your library")
    }

    private func picked(
        _ book: Book,
        summary: BookDataSummary?,
        isLoading: Bool,
        caption: String,
        onChange: @escaping () -> Void,
        onContinue: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(caption)
                .font(.subheadline)
                .foregroundStyle(IshiTheme.onSurfaceVariant)

            HStack(alignment: .top, spacing: 12) {
                BookRow(book: book)
                Spacer(minLength: 0)
                Button("Change", action: onChange)
                    .font(.subheadline)
            }

            if isLoading {
                Text("Loading stats\u{2026}")
                    .font(.footnote)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
            } else if let summary {
                FlowLayout(spacing: 6) {
                    ForEach(summary.chips, id: \.self) { chip in
                        Text(chip)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(IshiTheme.surfaceVariant, in: Capsule())
                    }
                }
            }

            Button(action: onContinue) {
                Text("Continue")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .background(accent, in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(IshiTheme.onAccent(settings.accentColor))
            .disabled(isLoading)
            .opacity(isLoading ? 0.5 : 1)

            Spacer(minLength: 0)
        }
        .padding(16)
    }

    // MARK: - Confirming

    @ViewBuilder
    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 16) {
            pair

            Text(
                "Everything the second book has \u{2014} progress, reading time, completed reads and annotations \u{2014} is replaced by the first book's. This can't be undone."
            )
            .font(.subheadline)
            .foregroundStyle(IshiTheme.error)

            if let errorMessage = model.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(IshiTheme.error)
            }

            HStack(spacing: 12) {
                Button("Back") { model.backToDestination() }
                    .font(.body)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 20)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(IshiTheme.outline))

                Button {
                    Task { await model.confirm() }
                } label: {
                    Text(model.isSubmitting ? "Migrating\u{2026}" : "Overwrite and Migrate")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .background(IshiTheme.error, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(IshiTheme.onError)
            }
            .disabled(model.isSubmitting)

            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private var finished: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The same two rows as the confirmation, for the same reason: "Dubliners now has
            // Dubliners's data" is not a result anyone can check.
            Label {
                Text("The data has moved.").font(.subheadline)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
            }

            pair

            Text("The book it came from keeps its own copy. Delete it from your library if it was a duplicate.")
                .font(.footnote)
                .foregroundStyle(IshiTheme.onSurfaceVariant)

            Button { dismiss() } label: {
                Text("Close")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .background(accent, in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(IshiTheme.onAccent(settings.accentColor))

            Spacer(minLength: 0)
        }
        .padding(16)
    }
}

private extension MigrateBookDataContent {

    /// Source above destination.
    ///
    /// Android names both books in a sentence, which says nothing at all when both are called
    /// "Dubliners" -- and two entries with the same title is the only reason anyone opens this
    /// screen. The rows carry the date each was added, which is what actually tells them apart.
    @ViewBuilder
    var pair: some View {
        if let source = model.source, let destination = model.destination {
            VStack(alignment: .leading, spacing: 8) {
                Text("From").font(.caption).foregroundStyle(IshiTheme.onSurfaceVariant)
                BookRow(book: source)
                Image(systemName: "arrow.down")
                    .font(.caption)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
                    .padding(.leading, 14)
                Text("To").font(.caption).foregroundStyle(IshiTheme.onSurfaceVariant)
                BookRow(book: destination)
            }
        }
    }
}

/// A book as a row: a placeholder-sized cover, the title, and the author under it.
private struct BookRow: View {

    let book: Book

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 4)
                .fill(IshiTheme.surfaceVariant)
                .frame(width: 36, height: 54)
                .overlay {
                    Image(systemName: book.isAudiobook ? "headphones" : "book.closed")
                        .font(.caption)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurface)
                    .lineLimit(1)
                if !book.author.isEmpty {
                    Text(book.author)
                        .font(.caption)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        .lineLimit(1)
                }
                // The line that makes the choice possible. Both entries are the same book with
                // the same author -- the newer one is the one the metadata edit produced.
                if let added = book.addedAt {
                    Text("Added \(Self.added.string(from: Millis.date(Int64(added))))")
                        .font(.caption2)
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        .lineLimit(1)
                }
            }
        }
    }

    private static let added: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
