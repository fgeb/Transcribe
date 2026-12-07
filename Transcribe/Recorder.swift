import AVFoundation
import Observation

/// Records the system's default audio input to ~/Music/Transcribe.
@MainActor
@Observable
final class Recorder {
    enum RecorderError: LocalizedError {
        case accessDenied
        case couldNotStart

        var errorDescription: String? {
            switch self {
            case .accessDenied:
                "Transcribe has no access to the microphone. Allow it in System Settings › Privacy & Security › Microphone."
            case .couldNotStart:
                "The recording could not be started. Check that an audio input is available."
            }
        }
    }

    /// Category that new recordings are put in.
    static let category = "Recordings"

    /// ~/Music/Transcribe
    nonisolated static let directory: URL = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Transcribe", isDirectory: true)

    private(set) var isRecording = false
    /// Seconds recorded so far.
    private(set) var elapsed: Double = 0
    /// Input level, 0 ... 1.
    private(set) var level: Double = 0

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var timer: Timer?

    /// Default name of a recording started at `date`, e.g. "Recording 2026-11-03 14-05-12".
    static func defaultName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return "Recording \(formatter.string(from: date))"
    }

    /// File name without characters that are not allowed in file names.
    static func fileName(for name: String) -> String {
        name.components(separatedBy: CharacterSet(charactersIn: "/:\\"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A URL in `directory` for `name` that does not exist yet.
    static func availableURL(for name: String, in directory: URL = directory, ext: String = "m4a",
                             excluding existing: URL? = nil) -> URL {
        let base = fileName(for: name).isEmpty ? "Recording" : fileName(for: name)
        var url = directory.appendingPathComponent(base).appendingPathExtension(ext)
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path), url.standardizedFileURL != existing?.standardizedFileURL {
            url = directory.appendingPathComponent("\(base) \(counter)").appendingPathExtension(ext)
            counter += 1
        }
        return url
    }

    /// Asks for microphone access if needed and starts recording.
    func start() async throws {
        guard !isRecording else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw RecorderError.accessDenied }
        default:
            throw RecorderError.accessDenied
        }

        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let url = Self.availableURL(for: Self.defaultName(for: Date()))
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 256_000,
            AVEncoderAudioQualityKey: AVAudioQuality.max.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            try? FileManager.default.removeItem(at: url)
            throw RecorderError.couldNotStart
        }
        self.recorder = recorder
        isRecording = true
        elapsed = 0
        level = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMeters() }
        }
    }

    /// Stops recording and returns the recorded file (nil if nothing was recorded).
    func stop() -> URL? {
        guard let recorder else { return nil }
        let recordedTime = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        timer?.invalidate()
        timer = nil
        isRecording = false
        level = 0
        guard recordedTime > 0 else {
            try? FileManager.default.removeItem(at: recorder.url)
            return nil
        }
        return recorder.url
    }

    private func updateMeters() {
        guard let recorder else { return }
        recorder.updateMeters()
        elapsed = recorder.currentTime
        let power = Double(max(recorder.averagePower(forChannel: 0), recorder.averagePower(forChannel: 1)))
        // -60 dB ... 0 dB -> 0 ... 1
        level = min(1, max(0, (power + 60) / 60))
    }
}
