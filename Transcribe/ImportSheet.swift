import SwiftUI

/// Asks for a name and category before files are added to the media list.
/// With several files only the category can be set; each item is named after its file.
struct ImportSheet: View {
    let urls: [URL]
    let categories: [String]
    let onImport: (_ title: String?, _ category: String?) -> Void
    let onCancel: () -> Void

    private enum CategoryChoice: Hashable {
        case none
        case existing(String)
        case new
    }

    @State private var name: String
    @State private var choice = CategoryChoice.none
    @State private var newCategory = ""
    @FocusState private var newCategoryFocused: Bool

    init(urls: [URL], categories: [String],
         onImport: @escaping (_ title: String?, _ category: String?) -> Void,
         onCancel: @escaping () -> Void) {
        self.urls = urls
        self.categories = categories
        self.onImport = onImport
        self.onCancel = onCancel
        _name = State(initialValue: urls.first?.lastPathComponent ?? "")
    }

    private var isBatch: Bool { urls.count > 1 }

    private var trimmedNewCategory: String {
        newCategory.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var category: String? {
        switch choice {
        case .none: nil
        case .existing(let category): category
        case .new: trimmedNewCategory.isEmpty ? nil : trimmedNewCategory
        }
    }

    /// nil when the name is empty or just the file name, so the item keeps following the file name.
    private var title: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == urls.first?.lastPathComponent ? nil : trimmed
    }

    private var canImport: Bool {
        !urls.isEmpty && !(choice == .new && trimmedNewCategory.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isBatch ? "Import \(urls.count) Files" : "Import File")
                .font(.headline)

            Form {
                if isBatch {
                    LabeledContent("Files") {
                        fileList
                    }
                } else {
                    LabeledContent("File") {
                        Text(urls.first?.lastPathComponent ?? "")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                    }
                    TextField("Name", text: $name, prompt: Text(urls.first?.lastPathComponent ?? ""))
                }
                Picker("Category", selection: $choice) {
                    Text("None").tag(CategoryChoice.none)
                    if !categories.isEmpty {
                        Divider()
                        ForEach(categories, id: \.self) { Text($0).tag(CategoryChoice.existing($0)) }
                    }
                    Divider()
                    Text("New Category…").tag(CategoryChoice.new)
                }
                if choice == .new {
                    TextField("New category", text: $newCategory, prompt: Text("Category name"))
                        .focused($newCategoryFocused)
                }
            }
            .onChange(of: choice) { _, newValue in
                if newValue == .new { newCategoryFocused = true }
            }

            if isBatch {
                Text("Each recording is named after its file.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Import") { onImport(isBatch ? nil : title, category) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canImport)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private var fileList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(urls, id: \.self) { url in
                    Text(url.lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxHeight: 120)
        .foregroundStyle(.secondary)
    }
}
