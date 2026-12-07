import AppKit
import AVFoundation
import Observation
import os
import UniformTypeIdentifiers

/// Order in which the mark slots appear (matches the number row of the keyboard).
let markSlots = [1, 2, 3, 4, 5, 6, 7, 8, 9, 0]

/// Owns the loaded recording and everything about its playback.
///
/// Audio runs through `AVAudioEngine` (player node -> time/pitch unit), which allows
/// pitch-preserving speed changes and independent pitch shifting. Audio is the master
/// clock; the (muted) video player follows it.
@MainActor
@Observable
final class PlayerModel {
    // MARK: File

    let library = MediaLibrary()
    let recorder = Recorder()
    private(set) var fileURL: URL?
    private(set) var isLoading = false
    private(set) var hasVideo = false
    private(set) var duration: Double = 0
    private(set) var peaks: Peaks?
    private(set) var videoPlayer: AVPlayer?
    var errorMessage: String?
    var errorTitle = "Could not open file"
    /// Files waiting for the import sheet to be confirmed.
    var pendingImport: [URL] = []

    // MARK: Playback

    private(set) var isPlaying = false
    private(set) var position: Double = 0
    /// Where playback was last started from (target of "return").
    private(set) var lastStartPosition: Double = 0
    /// Loop region of the running playback, nil when not looping.
    private(set) var activeLoop: ClosedRange<Double>?
    /// Playback speed, minSpeed ... 1.5.
    private(set) var speed: Double = 1
    /// Slowest rate AVAudioUnitTimePitch supports (1/32, about 3.1 %).
    static let minSpeed = 1.0 / 32
    private(set) var pitchSemitones = 0
    private(set) var pitchCents: Double = 0
    /// Playback volume, 0 ... 1, independent of the system volume. Kept across launches.
    private(set) var volume: Double = UserDefaults.standard.object(forKey: PlayerModel.volumeDefaultsKey) as? Double ?? 1

    // MARK: Marks & loop

    /// Mark positions in seconds, keyed by number key (0-9).
    private(set) var marks: [Int: Double] = [:]
    var loopEnabled = false { didSet { loopSettingsChanged() } }
    /// Loop start mark; nil = the mark before the playback start position.
    var loopFromMark: Int? = nil { didSet { loopSettingsChanged() } }
    /// Loop end mark; nil = the mark following the loop start.
    var loopToMark: Int? = nil { didSet { loopSettingsChanged() } }

    // MARK: Waveform viewport

    private(set) var viewStart: Double = 0
    private(set) var viewDuration: Double = 0
    var followPlayhead = true

    // MARK: Private

    private struct Schedule {
        let startFrame: AVAudioFramePosition
        let totalFrames: AVAudioFramePosition
        let loop: (a: AVAudioFramePosition, b: AVAudioFramePosition)?
        let sampleRate: Double
    }

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    @ObservationIgnored private var audioFile: AVAudioFile?
    /// Second handle on the PCM file, used for reading loop buffers while the player streams.
    @ObservationIgnored private var loopReader: AVAudioFile?
    @ObservationIgnored private var pcmURL: URL?
    @ObservationIgnored private var schedule: Schedule?
    @ObservationIgnored private var cachedLoop: (a: AVAudioFramePosition, b: AVAudioFramePosition, buffer: AVAudioPCMBuffer)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var isRestoring = false
    @ObservationIgnored private var videoSeekInFlight = false
    @ObservationIgnored private var pendingVideoSeek: Double?
    /// Host time before which drift is not checked, giving a fresh video lock time to settle.
    @ObservationIgnored private var videoLockSettleHost: UInt64 = 0
    #if DEBUG
    /// Set by lockVideo; the first tick after the lock has settled logs the audio/video offset once.
    @ObservationIgnored private var logSyncAfterSettle = false
    private static let syncLog = Logger(subsystem: "Transcribe", category: "AVSync")
    #endif
    private static let volumeDefaultsKey = "volume"

    init() {
        try? FileManager.default.removeItem(at: AudioDecoder.tempDirectory)
        engine.attach(playerNode)
        engine.attach(timePitch)
        setVolume(volume)

        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.engineConfigurationChanged() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            try? FileManager.default.removeItem(at: AudioDecoder.tempDirectory)
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Keep a recording that is still running when the app quits.
            MainActor.assumeIsolated { self?.stopRecording() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let handled = MainActor.assumeIsolated { self.handleKeyDown(event) }
            return handled ? nil : event
        }
    }

    // MARK: - Opening files

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audiovisualContent]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        panel.message = "Choose audio or video files to import"
        guard panel.runModal() == .OK else { return }
        requestImport(panel.urls)
    }

    /// Shows the import sheet for the files.
    func requestImport(_ urls: [URL]) {
        pendingImport = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
    }

    /// Adds the files to the media list and opens the first one.
    /// `title` is only used for a single file; in a batch every item is named after its file.
    func importFiles(_ urls: [URL], title: String?, category: String?) {
        for url in urls {
            library.import(url, title: urls.count == 1 ? title : nil, category: category)
        }
        if let first = urls.first { open(url: first) }
    }

    // MARK: - Recording

    func toggleRecording() {
        recorder.isRecording ? stopRecording() : startRecording()
    }

    func startRecording() {
        Task {
            do {
                try await recorder.start()
            } catch {
                showError(title: "Could not record", message: error.localizedDescription)
            }
        }
    }

    /// Stops recording, adds the file to the "Recordings" category and opens it.
    func stopRecording() {
        guard let url = recorder.stop() else { return }
        library.import(url, title: url.deletingPathExtension().lastPathComponent, category: Recorder.category)
        open(url: url)
    }

    /// Renames a media item; for own recordings the file is renamed too.
    func rename(itemID: MediaItem.ID, to name: String) {
        let wasOpen = library.item(for: fileURL)?.id == itemID
        library.rename(itemID, to: name)
        if wasOpen, let url = library.items.first(where: { $0.id == itemID })?.url { fileURL = url }
    }

    func showError(title: String, message: String?) {
        errorTitle = title
        errorMessage = message
    }

    func open(itemID: MediaItem.ID) {
        guard let url = library.resolve(itemID) else {
            let path = library.items.first { $0.id == itemID }?.path ?? ""
            errorMessage = "The file was not found.\n\(path)"
            return
        }
        open(url: url)
    }

    func open(url: URL) {
        guard !isLoading else { return }
        Task { await load(url) }
    }

    private func load(_ url: URL) async {
        stopPlayback()
        isLoading = true
        defer { isLoading = false }

        let decoded: DecodedAudio
        do {
            decoded = try await Task.detached(priority: .userInitiated) {
                try await AudioDecoder.decode(url: url)
            }.value
        } catch {
            errorMessage = "„\(url.lastPathComponent)“ could not be opened.\n\(error.localizedDescription)"
            return
        }

        do {
            let file = try AVAudioFile(forReading: decoded.pcmURL)
            let reader = try AVAudioFile(forReading: decoded.pcmURL)
            engine.stop()
            engine.disconnectNodeOutput(playerNode)
            engine.disconnectNodeOutput(timePitch)
            engine.connect(playerNode, to: timePitch, format: file.processingFormat)
            engine.connect(timePitch, to: engine.mainMixerNode, format: file.processingFormat)
            engine.prepare()
            try engine.start()

            if let old = pcmURL { try? FileManager.default.removeItem(at: old) }
            pcmURL = decoded.pcmURL
            audioFile = file
            loopReader = reader
            cachedLoop = nil
        } catch {
            try? FileManager.default.removeItem(at: decoded.pcmURL)
            errorMessage = "Audio output could not be started.\n\(error.localizedDescription)"
            return
        }

        fileURL = url
        duration = Double(decoded.frameCount) / decoded.sampleRate
        peaks = decoded.peaks
        hasVideo = decoded.hasVideo
        library.add(url)
        library.update(url, duration: duration, hasVideo: hasVideo)
        if decoded.hasVideo {
            let player = AVPlayer(url: url)
            player.isMuted = true
            player.actionAtItemEnd = .pause
            // Required for setRate(_:time:atHostTime:), which locks the video to the audio clock.
            player.automaticallyWaitsToMinimizeStalling = false
            videoPlayer = player
        } else {
            videoPlayer = nil
        }
        position = 0
        lastStartPosition = 0
        restoreSession(for: url)
        setView(start: 0, duration: duration)
    }

    // MARK: - Session persistence

    private func restoreSession(for url: URL) {
        isRestoring = true
        defer { isRestoring = false }
        let session = SessionStore.load(for: url) ?? Session()
        marks = session.marks
        loopEnabled = false
        loopFromMark = session.loopFromMark
        loopToMark = session.loopToMark
        setSpeed(session.speed)
        setPitch(semitones: session.pitchSemitones, cents: session.pitchCents)
    }

    private func persist() {
        guard !isRestoring, let url = fileURL else { return }
        SessionStore.save(
            Session(marks: marks, loopFromMark: loopFromMark, loopToMark: loopToMark,
                    speed: speed, pitchSemitones: pitchSemitones, pitchCents: pitchCents),
            for: url)
    }

    // MARK: - Transport

    /// Current playback position, computed from the audio clock while playing.
    var currentPosition: Double { isPlaying ? currentPlaybackPosition() : position }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard audioFile != nil, !isPlaying else { return }
        startPlayback(from: position >= duration - 0.01 ? 0 : position)
    }

    func pause() {
        guard isPlaying else { return }
        position = currentPlaybackPosition()
        stopPlayback()
        seekVideo(to: position)
    }

    func seek(to time: Double) {
        guard audioFile != nil else { return }
        let t = clampTime(time)
        if isPlaying {
            startPlayback(from: t)
        } else {
            position = t
            ensureVisible(t)
            seekVideo(to: t)
        }
    }

    /// Seeking from the waveform. While playing, only the final position (mouse up) restarts playback.
    func scrub(to time: Double, final: Bool) {
        if !isPlaying || final { seek(to: time) }
    }

    func nudge(by seconds: Double) {
        seek(to: currentPosition + seconds)
    }

    func returnToLastStart() {
        seek(to: lastStartPosition)
    }

    func setSpeed(_ value: Double) {
        let clamped = min(1.5, max(Self.minSpeed, (value * 1000).rounded() / 1000))
        speed = clamped
        timePitch.rate = Float(clamped)
        if isPlaying { lockVideo(to: currentPlaybackPosition(), atHostTime: mach_absolute_time()) }
        persist()
    }

    func changeSpeed(by delta: Double) {
        setSpeed(speed + delta)
    }

    func setPitch(semitones: Int, cents: Double) {
        pitchSemitones = min(12, max(-12, semitones))
        pitchCents = min(50, max(-50, cents.rounded()))
        timePitch.pitch = Float(pitchSemitones * 100) + Float(pitchCents)
        persist()
    }

    func setVolume(_ value: Double) {
        volume = min(1, max(0, value))
        // Squared, so the slider feels even to the ear instead of only changing near the bottom.
        engine.mainMixerNode.outputVolume = Float(volume * volume)
        UserDefaults.standard.set(volume, forKey: Self.volumeDefaultsKey)
    }

    // MARK: - Marks

    /// Number key without modifiers: jump to the mark and play, or set it if it is empty.
    func markKeyPressed(_ slot: Int) {
        if marks[slot] != nil { jump(toMark: slot) } else { setMark(slot) }
    }

    func jump(toMark slot: Int) {
        guard let t = marks[slot], audioFile != nil else { return }
        startPlayback(from: t)
    }

    func setMark(_ slot: Int) {
        guard audioFile != nil else { return }
        marks[slot] = currentPosition
        persist()
    }

    func moveMark(_ slot: Int, to time: Double) {
        guard marks[slot] != nil else { return }
        marks[slot] = clampTime(time)
        persist()
    }

    func deleteMark(_ slot: Int) {
        guard marks[slot] != nil else { return }
        marks[slot] = nil
        if loopFromMark == slot { loopFromMark = nil }
        if loopToMark == slot { loopToMark = nil }
        persist()
    }

    func clearMarks() {
        marks = [:]
        loopFromMark = nil
        loopToMark = nil
        persist()
    }

    // MARK: - Loop

    /// The loop region shown in the waveform.
    var displayedLoop: ClosedRange<Double>? {
        isPlaying ? activeLoop : loopRange(startingAt: position)
    }

    /// Loop region that applies when playback starts at `time`.
    func loopRange(startingAt time: Double) -> ClosedRange<Double>? {
        guard loopEnabled, duration > 0 else { return nil }
        let times = marks.values.sorted()
        let epsilon = 0.01
        var a = loopFromMark.flatMap { marks[$0] } ?? times.last(where: { $0 <= time + epsilon }) ?? 0
        var b = loopToMark.flatMap { marks[$0] } ?? times.first(where: { $0 > a + epsilon }) ?? duration
        if b < a { swap(&a, &b) }
        guard b - a >= 0.05 else { return nil }
        return a...b
    }

    private func loopSettingsChanged() {
        persist()
        if isPlaying { startPlayback(from: currentPlaybackPosition()) }
    }

    // MARK: - Viewport

    func setView(start: Double, duration newDuration: Double) {
        guard duration > 0 else {
            viewStart = 0
            viewDuration = 0
            return
        }
        let d = min(duration, max(min(0.25, duration), newDuration))
        let s = min(max(0, start), duration - d)
        if d != viewDuration { viewDuration = d }
        if s != viewStart { viewStart = s }
    }

    /// Zooms by `factor` (> 1 zooms in) keeping `anchor` at the same screen position.
    func zoom(by factor: Double, around anchor: Double? = nil) {
        guard duration > 0, factor > 0, viewDuration > 0 else { return }
        let viewRange = viewStart...(viewStart + viewDuration)
        let a = anchor.flatMap { viewRange.contains($0) ? $0 : nil }
            ?? (viewRange.contains(position) ? position : viewStart + viewDuration / 2)
        let newDuration = viewDuration / factor
        let relative = (a - viewStart) / viewDuration
        setView(start: a - relative * newDuration, duration: newDuration)
    }

    func zoomToFit() {
        setView(start: 0, duration: duration)
    }

    private func ensureVisible(_ t: Double) {
        guard viewDuration > 0, !(viewStart...(viewStart + viewDuration)).contains(t) else { return }
        setView(start: t - viewDuration * 0.1, duration: viewDuration)
    }

    // MARK: - Audio engine

    private func startPlayback(from time: Double) {
        guard let file = audioFile else { return }
        if !engine.isRunning {
            do { try engine.start() } catch {
                errorMessage = "Audio output could not be started.\n\(error.localizedDescription)"
                return
            }
        }
        generation += 1
        let currentGeneration = generation
        playerNode.stop()
        // The time/pitch unit keeps buffered input and its stretch state across stop();
        // without a reset its real lookahead after a seek depends on what played before.
        timePitch.reset()

        let sampleRate = file.processingFormat.sampleRate
        let total = file.length
        var start = min(max(0, AVAudioFramePosition((time * sampleRate).rounded())), total)
        if start >= total - 1 { start = 0 }

        var loop = loopRange(startingAt: Double(start) / sampleRate)
        var loopFrames: (a: AVAudioFramePosition, b: AVAudioFramePosition)?
        if let range = loop {
            let a = AVAudioFramePosition(range.lowerBound * sampleRate)
            let b = min(total, AVAudioFramePosition(range.upperBound * sampleRate))
            if start >= b { start = a }
            if let buffer = loopBuffer(from: a, to: b) {
                // Play up to the loop end, then repeat the loop buffer seamlessly.
                playerNode.scheduleSegment(file, startingFrame: start, frameCount: AVAudioFrameCount(b - start), at: nil)
                playerNode.scheduleBuffer(buffer, at: nil, options: .loops)
                loopFrames = (a, b)
            } else {
                loop = nil
            }
        }
        if loopFrames == nil {
            playerNode.scheduleSegment(
                file, startingFrame: start, frameCount: AVAudioFrameCount(total - start), at: nil,
                completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                Task { @MainActor in self?.playbackReachedEnd(generation: currentGeneration) }
            }
        }

        schedule = Schedule(startFrame: start, totalFrames: total, loop: loopFrames, sampleRate: sampleRate)
        activeLoop = loop
        position = Double(start) / sampleRate
        lastStartPosition = position
        // Start the audio slightly in the future so the video can be started at the exact
        // moment the first sample becomes audible.
        let startHost = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05)
        playerNode.play(at: AVAudioTime(hostTime: startHost))
        isPlaying = true
        ensureVisible(position)
        startTimer()

        let latency = lookaheadFrames(sampleRate: sampleRate) / (sampleRate * speed)
        lockVideo(to: position, atHostTime: startHost + AVAudioTime.hostTime(forSeconds: latency))
    }

    private func stopPlayback() {
        generation += 1
        playerNode.stop()
        timePitch.reset()
        isPlaying = false
        activeLoop = nil
        schedule = nil
        timer?.invalidate()
        timer = nil
        videoPlayer?.pause()
    }

    private func playbackReachedEnd(generation finished: Int) {
        guard finished == generation, isPlaying else { return }
        stopPlayback()
        position = duration
        seekVideo(to: position)
    }

    private func loopBuffer(from a: AVAudioFramePosition, to b: AVAudioFramePosition) -> AVAudioPCMBuffer? {
        if let cachedLoop, cachedLoop.a == a, cachedLoop.b == b { return cachedLoop.buffer }
        guard let reader = loopReader, b > a,
              let buffer = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(b - a))
        else { return nil }
        do {
            reader.framePosition = a
            try reader.read(into: buffer, frameCount: AVAudioFrameCount(b - a))
        } catch {
            return nil
        }
        cachedLoop = (a, b, buffer)
        return buffer
    }

    /// Source frames the player node is ahead of what is audible: the time/pitch unit pulls
    /// ahead (measured: 2048 + 1536 × rate source frames; it reports no latency itself),
    /// plus the hardware output latency.
    private func lookaheadFrames(sampleRate: Double) -> Double {
        2048 + 1536 * speed + engine.outputNode.presentationLatency * speed * sampleRate
    }

    /// Maps the player node's clock to the position that is audible right now.
    /// The node's sample time counts source frames, so it already accounts for the speed.
    private func currentPlaybackPosition() -> Double {
        guard isPlaying, let schedule,
              let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime)
        else { return position }
        // Extrapolate from the last render cycle to now, so the position doesn't jitter by an IO buffer.
        var rendered = Double(playerTime.sampleTime)
        if nodeTime.isHostTimeValid {
            let elapsed = AVAudioTime.seconds(forHostTime: mach_absolute_time())
                - AVAudioTime.seconds(forHostTime: nodeTime.hostTime)
            rendered += min(0.1, max(0, elapsed)) * speed * schedule.sampleRate
        }
        let played = max(0, AVAudioFramePosition(rendered - lookaheadFrames(sampleRate: schedule.sampleRate)))
        let frame: AVAudioFramePosition
        if let loop = schedule.loop {
            let firstPass = loop.b - schedule.startFrame
            frame = played < firstPass
                ? schedule.startFrame + played
                : loop.a + (played - firstPass) % (loop.b - loop.a)
        } else {
            frame = min(schedule.startFrame + played, schedule.totalFrames)
        }
        return Double(frame) / schedule.sampleRate
    }

    private func engineConfigurationChanged() {
        // Output device changed (e.g. headphones plugged in): restart where we were.
        let wasPlaying = isPlaying
        let resumeAt = position
        stopPlayback()
        try? engine.start()
        if wasPlaying { startPlayback(from: resumeAt) }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard isPlaying else { return }
        let previous = position
        let now = currentPlaybackPosition()
        position = now
        let jumpedBack = now < previous - 0.05

        if followPlayhead, viewDuration < duration {
            let viewEnd = viewStart + viewDuration
            let leftView = previous <= viewEnd && now > viewEnd
            if leftView || (jumpedBack && !(viewStart...viewEnd).contains(now)) {
                setView(start: now - viewDuration * 0.05, duration: viewDuration)
            }
        }
        syncVideoWhilePlaying(forceSeek: jumpedBack)
    }

    // MARK: - Video sync

    private func seekVideo(to time: Double) {
        guard let player = videoPlayer else { return }
        if videoSeekInFlight {
            pendingVideoSeek = time
            return
        }
        videoSeekInFlight = true
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] _ in
            Task { @MainActor in self?.videoSeekFinished() }
        }
    }

    private func videoSeekFinished() {
        videoSeekInFlight = false
        // While playing, the video is driven by lockVideo instead.
        if let next = pendingVideoSeek, !isPlaying {
            pendingVideoSeek = nil
            seekVideo(to: next)
        }
    }

    /// Locks the video timebase to the audio clock: file time `time` is shown at `hostTime`.
    /// AVPlayer then runs on the same host clock, without further rate adjustments.
    private func lockVideo(to time: Double, atHostTime hostTime: UInt64) {
        guard let player = videoPlayer, player.currentItem?.status == .readyToPlay else { return }
        pendingVideoSeek = nil
        player.setRate(Float(speed), time: CMTime(seconds: time, preferredTimescale: 600),
                       atHostTime: CMClockMakeHostTimeFromSystemUnits(hostTime))
        videoLockSettleHost = hostTime + AVAudioTime.hostTime(forSeconds: 0.3)
        #if DEBUG
        logSyncAfterSettle = true
        #endif
    }

    /// Re-locks the video when it jumped (loop wrap) or drifted by more than a frame.
    private func syncVideoWhilePlaying(forceSeek: Bool) {
        guard let player = videoPlayer else { return }
        let now = mach_absolute_time()
        #if DEBUG
        if logSyncAfterSettle, now > videoLockSettleHost {
            logSyncAfterSettle = false
            let video = player.currentTime().seconds
            let offsetMs = (position - video) / speed * 1000
            Self.syncLog.debug(
                "speed \(self.speed, format: .fixed(precision: 3)) audio(est) \(self.position, format: .fixed(precision: 3)) video \(video, format: .fixed(precision: 3)) offset \(offsetMs, format: .fixed(precision: 1)) ms wall")
        }
        #endif
        if !forceSeek {
            // Tolerance in media time, scaled so it stays ~20 ms of wall time at any speed
            // (with a 1 ms floor so very slow speeds don't re-lock on clock jitter).
            guard now > videoLockSettleHost,
                  abs(position - player.currentTime().seconds) > max(0.001, 0.02 * speed)
            else { return }
        }
        lockVideo(to: position, atHostTime: now)
    }

    // MARK: - Keyboard

    /// Key codes of the number row and the numeric keypad (layout independent).
    private static let digitKeyCodes: [UInt16: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 0,
        83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9, 82: 0,
    ]

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // Leave typing in text fields and dialogs alone.
        if let textView = event.window?.firstResponder as? NSTextView, textView.isFieldEditor { return false }
        if event.window is NSPanel { return false }
        guard fileURL != nil, !isLoading else { return false }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) { return false }
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)

        if let slot = Self.digitKeyCodes[event.keyCode] {
            if option {
                deleteMark(slot)
            } else if shift {
                setMark(slot)
            } else {
                markKeyPressed(slot)
            }
            return true
        }

        switch event.keyCode {
        case 49: togglePlay()  // space
        case 36, 76: returnToLastStart()  // return, enter
        case 123: nudge(by: option ? -0.1 : shift ? -5 : -1)  // left
        case 124: nudge(by: option ? 0.1 : shift ? 5 : 1)  // right
        case 126: changeSpeed(by: option ? 0.001 : shift ? 0.05 : 0.01)  // up
        case 125: changeSpeed(by: option ? -0.001 : shift ? -0.05 : -0.01)  // down
        case 115: seek(to: 0)  // home
        case 119: seek(to: duration)  // end
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "l": loopEnabled.toggle()
            case "f": followPlayhead.toggle()
            case "+", "=": setPitch(semitones: pitchSemitones + 1, cents: pitchCents)
            case "-": setPitch(semitones: pitchSemitones - 1, cents: pitchCents)
            default: return false
            }
        }
        return true
    }

    private func clampTime(_ t: Double) -> Double {
        min(max(0, t), duration)
    }
}
