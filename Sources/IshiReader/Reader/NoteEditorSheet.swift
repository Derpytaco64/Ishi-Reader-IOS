import SwiftUI

/// Writing or editing one note.
///
/// **No view mode, where Android's dialog has one.** `NoteEditorDialog` opens an existing note
/// read-only with an Edit button that swaps in a text field. That makes sense where the body is
/// drawn as plain text and the dialog is small -- but nothing on either client renders a note's
/// Markdown (see finding 60), so a read-only mode shows the identical characters the editable one
/// does and costs a tap to get past. This opens editable, and the keyboard with it.
struct NoteEditorSheet: View {

    let draft: AnnotationsController.NoteDraft
    let onSave: (String) -> Void
    /// Non-nil only for a note that already exists.
    let onDelete: (() -> Void)?

    @State private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(
        draft: AnnotationsController.NoteDraft,
        onSave: @escaping (String) -> Void,
        onDelete: (() -> Void)?
    ) {
        self.draft = draft
        self.onSave = onSave
        self.onDelete = onDelete
        self._text = State(initialValue: draft.text)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                // The passage the note is about, when there is one. Android's dialog shows only
                // the note; with the book hidden behind a sheet, "which sentence was this?" is a
                // question the reader otherwise has to dismiss the sheet to answer.
                if let quote = draft.quote {
                    Text("\u{201C}\(quote)\u{201D}")
                        .font(.footnote)
                        .italic()
                        .foregroundStyle(IshiTheme.onSurfaceVariant)
                        .lineLimit(4)
                        // `TextEditor` insets its own text by about this much, and a quote
                        // sitting five points to the left of the note it belongs to is the kind
                        // of thing that reads as sloppy without being nameable.
                        .padding(.leading, 5)
                }

                TextEditor(text: $text)
                    .font(.body)
                    .focused($isFocused)
                    .scrollContentBackground(.hidden)
                    // Bounded, not merely a minimum. A `TextEditor` takes every point it is
                    // offered, so a minimum height let it swallow the whole sheet and pushed
                    // "Delete note" to the bottom of the screen -- where the keyboard would have
                    // covered it anyway. It scrolls past this, and the note stays next to its own
                    // controls.
                    .frame(height: 200)
                    .overlay(alignment: .topLeading) {
                        // `TextEditor` has no placeholder of its own.
                        if text.isEmpty {
                            Text("Write a note\u{2026}")
                                .font(.body)
                                .foregroundStyle(IshiTheme.onSurfaceVariant)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }

                if let onDelete {
                    Button(role: .destructive) {
                        // No `dismiss()` -- see the Save button.
                        onDelete()
                    } label: {
                        Label("Delete note", systemImage: "trash")
                            .font(.subheadline)
                    }
                    .padding(.top, 4)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle(draft.isExisting ? "Note" : "Add note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        // **Deliberately no `dismiss()`.** This sheet is presented off the
                        // draft's existence, and dismissing clears the draft through that
                        // binding. `onSave` starts a task that reads the draft when it runs, so a
                        // `dismiss()` here would be a race the save loses more often than not --
                        // the draft would be nil by then and the note would be silently dropped.
                        // Saving clears the draft itself, which closes the sheet.
                        onSave(text)
                    }
                    .font(.body.weight(.semibold))
                    // An existing note may be saved empty, which deletes it -- see
                    // `saveNoteDraft`. A new one that was never written has nothing to save.
                    .disabled(!draft.isExisting && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { isFocused = true }
        }
    }
}
