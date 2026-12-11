import SwiftUI

/// Create or rename a shelf: a name, and an emoji from the website's own picker.
struct ShelfFormSheet: View {

    @Bindable var model: ShelvesViewModel

    var body: some View {
        NavigationStack {
            if model.form != nil {
                ShelfFormBody(
                    name: Binding(
                        get: { model.form?.name ?? "" },
                        set: { model.form?.name = $0 }
                    ),
                    icon: Binding(
                        get: { model.form?.icon ?? defaultShelfIcon },
                        set: { model.form?.icon = $0 }
                    ),
                    isEditing: model.form?.isEditing == true,
                    canSubmit: model.form?.canSubmit == true,
                    onCancel: { model.closeForm() },
                    onSubmit: { Task { await model.submitForm() } }
                )
            }
        }
    }
}

/// The form itself, with no view model, so the screenshot harness can render it.
struct ShelfFormBody: View {

    @Binding var name: String
    @Binding var icon: String
    let isEditing: Bool
    let canSubmit: Bool
    let onCancel: () -> Void
    let onSubmit: () -> Void

    @State private var iconQuery = ""

    private var choices: [ShelfIcon] { shelfIconChoices.matching(iconQuery) }

    var body: some View {
        VStack(spacing: 0) {
            nameField
            Divider()
            iconPicker
        }
        .background(IshiTheme.background)
        .navigationTitle(isEditing ? "Rename Shelf" : "New Shelf")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isEditing ? "Save" : "Create", action: onSubmit)
                    .disabled(!canSubmit)
                    .fontWeight(.semibold)
            }
        }
    }

    private var nameField: some View {
        HStack(spacing: 12) {
            // The chosen emoji doubles as the preview: there is nowhere else on this sheet it
            // would be shown, and the picker grid below is too dense to pick a selection out of.
            Text(icon)
                .font(.largeTitle)
                .frame(width: 52, height: 52)
                .background(IshiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            TextField("Shelf name", text: $name)
                .textFieldStyle(.plain)
                .font(.body)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(IshiTheme.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(16)
    }

    private var iconPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Searched by label, not by emoji: nobody can type the picture they are looking for.
            TextField("Search icons", text: $iconQuery)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(IshiTheme.surfaceVariant, in: Capsule())
                .padding(.horizontal, 16)

            if choices.isEmpty {
                Text("No icons match \u{201C}\(iconQuery)\u{201D}")
                    .font(.subheadline)
                    .foregroundStyle(IshiTheme.onSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(32)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                        ForEach(choices) { choice in
                            Button { icon = choice.icon } label: {
                                Text(choice.icon)
                                    .font(.title2)
                                    .frame(width: 44, height: 44)
                                    .background(
                                        choice.icon == icon ? IshiTheme.accentContainer : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(choice.label)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
    }
}

#if DEBUG
#Preview("New shelf") {
    NavigationStack {
        ShelfFormBody(
            name: .constant("Reading Next"),
            icon: .constant(defaultShelfIcon),
            isEditing: false,
            canSubmit: true,
            onCancel: {},
            onSubmit: {}
        )
    }
}
#endif
