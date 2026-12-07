import Foundation

/// Per-file state that is restored when the same recording is opened again.
struct Session: Codable {
    var marks: [Int: Double] = [:]
    var loopFromMark: Int?
    var loopToMark: Int?
    var speed: Double = 1
    var pitchSemitones: Int = 0
    var pitchCents: Double = 0
}

/// Stores sessions in ~/Library/Application Support/Transcribe/sessions.json, keyed by file path.
enum SessionStore {
    /// ~/Library/Application Support/Transcribe
    static let directory: URL = {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Transcribe", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    private static let storeURL = directory.appendingPathComponent("sessions.json")

    static func load(for fileURL: URL) -> Session? {
        loadAll()[key(for: fileURL)]
    }

    static func save(_ session: Session, for fileURL: URL) {
        var all = loadAll()
        all[key(for: fileURL)] = session
        saveAll(all)
    }

    /// Keeps the session of a file that was moved or renamed.
    static func move(from oldURL: URL, to newURL: URL) {
        var all = loadAll()
        guard let session = all.removeValue(forKey: key(for: oldURL)) else { return }
        all[key(for: newURL)] = session
        saveAll(all)
    }

    static func key(for fileURL: URL) -> String {
        fileURL.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func saveAll(_ all: [String: Session]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(all) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    private static func loadAll() -> [String: Session] {
        guard let data = try? Data(contentsOf: storeURL) else { return [:] }
        return (try? JSONDecoder().decode([String: Session].self, from: data)) ?? [:]
    }
}
