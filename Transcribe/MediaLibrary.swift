import AppKit
import AVFoundation
import Observation

/// An imported recording. Its marks, loop and speed/pitch setup live in `SessionStore`.
struct MediaItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var path: String
    /// Lets the file be found again after it was moved or renamed.
    var bookmark: Data?
    var added = Date()
    var duration: Double?
    var hasVideo: Bool?
    /// Name chosen on import; nil shows the file name.
    var title: String?
    var category: String?

    var url: URL { URL(fileURLWithPath: path) }
    var fileName: String { url.lastPathComponent }
    var name: String { title ?? fileName }
    /// Sort key for the category column (uncategorized first).
    var sortCategory: String { category ?? "" }
    /// Sort key for the length column (unknown lengths first).
    var sortDuration: Double { duration ?? -1 }
}

/// The list of imported recordings, stored in ~/Library/Application Support/Transcribe/library.json.
@MainActor
@Observable
final class MediaLibrary {
    private(set) var items: [MediaItem] = []
    /// Items whose file can currently not be found.
    private(set) var missing: Set<MediaItem.ID> = []
    /// Categories that were created, including ones no item uses (yet).
    private var addedCategories: [String] = []

    private static let storeURL = SessionStore.directory.appendingPathComponent("library.json")
    private static let categoriesURL = SessionStore.directory.appendingPathComponent("categories.json")

    /// All known categories, sorted by name.
    var categories: [String] {
        Set(addedCategories + items.compactMap(\.category))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    init() {
        if let data = try? Data(contentsOf: Self.storeURL),
           let stored = try? JSONDecoder().decode([MediaItem].self, from: data) {
            items = stored
        }
        if let data = try? Data(contentsOf: Self.categoriesURL),
           let stored = try? JSONDecoder().decode([String].self, from: data) {
            addedCategories = stored
        }
        refreshAvailability()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAvailability() }
        }
    }

    func item(for url: URL?) -> MediaItem? {
        guard let url else { return nil }
        let path = SessionStore.key(for: url)
        return items.first { $0.path == path }
    }

    /// Adds the file to the library (if it isn't there yet) and returns its entry.
    @discardableResult
    func add(_ url: URL) -> MediaItem {
        if let existing = item(for: url) { return existing }
        let item = MediaItem(
            path: SessionStore.key(for: url),
            bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
        items.append(item)
        save()
        loadMetadata(for: item)
        return item
    }

    /// Adds the file (or updates its entry if it was imported before) with the given name and category.
    func `import`(_ url: URL, title: String?, category: String?) {
        let id = add(url).id
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].title = title
        items[index].category = category
        if let category { addCategory(category) }
        save()
    }

    /// Changes the shown name. Files of own recordings (in ~/Music/Transcribe) are renamed to match.
    func rename(_ id: MediaItem.ID, to name: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let url = resolve(id),
           SessionStore.key(for: url.deletingLastPathComponent()) == SessionStore.key(for: Recorder.directory) {
            let newURL = Recorder.availableURL(for: trimmed, ext: url.pathExtension, excluding: url)
            if newURL.lastPathComponent != url.lastPathComponent,
               (try? FileManager.default.moveItem(at: url, to: newURL)) != nil {
                SessionStore.move(from: url, to: newURL)
                items[index].path = SessionStore.key(for: newURL)
                items[index].bookmark = try? newURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            }
        }
        items[index].title = trimmed.isEmpty ? nil : trimmed
        save()
    }

    func addCategory(_ category: String) {
        guard !categories.contains(category) else { return }
        addedCategories.append(category)
        saveCategories()
    }

    func remove(ids: Set<MediaItem.ID>) {
        items.removeAll { ids.contains($0.id) }
        missing.subtract(ids)
        save()
    }

    /// Stores what is known after the file was loaded for playback.
    func update(_ url: URL, duration: Double, hasVideo: Bool) {
        guard let index = items.firstIndex(where: { $0.path == SessionStore.key(for: url) }),
              items[index].duration != duration || items[index].hasVideo != hasVideo
        else { return }
        items[index].duration = duration
        items[index].hasVideo = hasVideo
        save()
    }

    /// Current location of the item's file, following it if it was moved or renamed.
    func resolve(_ id: MediaItem.ID) -> URL? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items[index]
        if FileManager.default.fileExists(atPath: item.path) {
            missing.remove(id)
            return item.url
        }
        var isStale = false
        guard let bookmark = item.bookmark,
              let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], bookmarkDataIsStale: &isStale),
              FileManager.default.fileExists(atPath: url.path)
        else {
            missing.insert(id)
            return nil
        }
        SessionStore.move(from: item.url, to: url)
        items[index].path = SessionStore.key(for: url)
        items[index].bookmark = (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? bookmark
        missing.remove(id)
        save()
        return url
    }

    private func refreshAvailability() {
        for item in items { _ = resolve(item.id) }
    }

    private func loadMetadata(for item: MediaItem) {
        Task {
            let asset = AVURLAsset(url: item.url)
            guard let duration = try? await asset.load(.duration) else { return }
            let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            guard let index = items.firstIndex(where: { $0.id == item.id }), items[index].duration == nil else { return }
            items[index].duration = duration.seconds
            items[index].hasVideo = !videoTracks.isEmpty
            save()
        }
    }

    private func saveCategories() {
        guard let data = try? JSONEncoder().encode(addedCategories) else { return }
        try? data.write(to: Self.categoriesURL, options: .atomic)
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: Self.storeURL, options: .atomic)
    }
}
