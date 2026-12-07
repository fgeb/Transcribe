import SwiftUI

/// Sidebar table of the imported recordings. Selecting a row opens it.
struct MediaListView: View {
    @Bindable var model: PlayerModel
    @Binding var renaming: MediaItem?
    @State private var sortOrder = [KeyPathComparator(\MediaItem.added, order: .reverse)]

    private var library: MediaLibrary { model.library }

    /// The selected row is always the open file.
    private var selection: Binding<MediaItem.ID?> {
        Binding(
            get: { library.item(for: model.fileURL)?.id },
            set: { id in
                if let id, id != library.item(for: model.fileURL)?.id { model.open(itemID: id) }
            })
    }

    var body: some View {
        Table(library.items.sorted(using: sortOrder), selection: selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { item in
                nameCell(item)
            }
            TableColumn("Category", value: \.sortCategory) { item in
                Text(item.category ?? "—")
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .width(min: 50, ideal: 80, max: 160)
            TableColumn("Length", value: \.sortDuration) { item in
                Text(item.duration.map { formatTime($0.rounded(.down), decimals: 0) } ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 44, ideal: 52, max: 70)
        }
        .contextMenu(forSelectionType: MediaItem.ID.self) { ids in
            if ids.count == 1, let id = ids.first, let item = library.items.first(where: { $0.id == id }) {
                Button("Rename…") { renaming = item }
                Button("Show in Finder") {
                    if let url = library.resolve(id) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                .disabled(library.missing.contains(item.id))
                Divider()
            }
            Button("Remove from List") { library.remove(ids: ids) }
                .disabled(ids.isEmpty)
        } primaryAction: { ids in
            if let id = ids.first { model.open(itemID: id) }
        }
        .onDeleteCommand {
            if let id = selection.wrappedValue { library.remove(ids: [id]) }
        }
        .overlay {
            if library.items.isEmpty {
                Text("No imported media")
                    .foregroundStyle(.secondary)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if model.recorder.isRecording { recordingBar }
                footer
            }
        }
    }

    private func nameCell(_ item: MediaItem) -> some View {
        let isMissing = library.missing.contains(item.id)
        return HStack(spacing: 6) {
            Image(systemName: isMissing ? "exclamationmark.triangle" : item.hasVideo == true ? "film" : "waveform")
                .foregroundStyle(isMissing ? .orange : .secondary)
                .frame(width: 16)
            Text(item.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isMissing ? .secondary : .primary)
        }
        .help(isMissing ? "File not found: \(item.path)" : item.path)
    }

    private var recordingBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "record.circle.fill")
                .foregroundStyle(.red)
                .symbolEffect(.pulse)
            Text(formatTime(model.recorder.elapsed.rounded(.down), decimals: 0))
                .monospacedDigit()
            LevelMeter(level: model.recorder.level)
                .frame(height: 6)
            Button("Stop") { model.stopRecording() }
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var footer: some View {
        HStack(spacing: 2) {
            Button { model.showOpenPanel() } label: {
                Image(systemName: "plus").frame(width: 20, height: 18)
            }
            .help("Import audio or video (⌘O)")
            Button {
                if let id = selection.wrappedValue { library.remove(ids: [id]) }
            } label: {
                Image(systemName: "minus").frame(width: 20, height: 18)
            }
            .help("Remove the selected recording from the list (the file is kept)")
            .disabled(selection.wrappedValue == nil)
            Spacer()
            Button { model.toggleRecording() } label: {
                Image(systemName: model.recorder.isRecording ? "stop.circle.fill" : "record.circle")
                    .foregroundStyle(.red)
                    .frame(width: 20, height: 18)
            }
            .help(model.recorder.isRecording
                  ? "Stop recording (⌘R)"
                  : "Record from the microphone to Music › Transcribe (⌘R)")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Horizontal bar showing the input level while recording.
struct LevelMeter: View {
    let level: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(level > 0.9 ? Color.red : level > 0.75 ? Color.orange : Color.green)
                    .frame(width: geometry.size.width * level)
            }
        }
        .animation(.linear(duration: 0.05), value: level)
    }
}
