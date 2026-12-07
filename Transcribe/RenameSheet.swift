import SwiftUI

/// Asks for a new name of a media item.
struct RenameSheet: View {
    let onRename: (_ name: String) -> Void
    let onCancel: () -> Void

    @State private var name: String

    init(name: String, onRename: @escaping (_ name: String) -> Void, onCancel: @escaping () -> Void) {
        self.onRename = onRename
        self.onCancel = onCancel
        _name = State(initialValue: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename")
                .font(.headline)
            TextField("Name", text: $name)
                .onSubmit { onRename(name) }
            Text("Own recordings in Music › Transcribe get the new file name as well.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Rename") { onRename(name) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
