import SwiftUI

struct ContentView: View {
    @Bindable var model: PlayerModel
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    /// Item whose rename sheet is shown.
    @State private var renaming: MediaItem?

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MediaListView(model: model, renaming: $renaming)
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 420)
        } detail: {
            Group {
                if model.fileURL == nil {
                    emptyState
                } else {
                    editor
                }
            }
            .frame(minWidth: 900, minHeight: 540)
            .overlay {
                if model.isLoading {
                    ProgressView("Loading audio…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty else { return false }
            model.requestImport(urls)
            return true
        }
        .sheet(isPresented: Binding(get: { !model.pendingImport.isEmpty }, set: { if !$0 { model.pendingImport = [] } })) {
            ImportSheet(urls: model.pendingImport, categories: model.library.categories) { title, category in
                let urls = model.pendingImport
                model.pendingImport = []
                model.importFiles(urls, title: title, category: category)
            } onCancel: {
                model.pendingImport = []
            }
        }
        .sheet(item: $renaming) { item in
            RenameSheet(name: item.name) { name in
                renaming = nil
                model.rename(itemID: item.id, to: name)
            } onCancel: {
                renaming = nil
            }
        }
        .alert(
            model.errorTitle,
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.showError(title: "Could not open file", message: nil) } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .navigationTitle(model.library.item(for: model.fileURL)?.name ?? model.fileURL?.lastPathComponent ?? "Transcribe")
        .task {
            // Allow `open -a Transcribe --args /path/to/file`.
            if model.fileURL == nil,
               let path = CommandLine.arguments.dropFirst().first(where: { FileManager.default.fileExists(atPath: $0) }) {
                model.open(url: URL(fileURLWithPath: path))
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("Drop audio or video files here")
                .font(.title2)
            HStack(spacing: 10) {
                Button("Import…") { model.showOpenPanel() }
                Button { model.toggleRecording() } label: {
                    Label(model.recorder.isRecording ? "Stop Recording" : "Record", systemImage: "record.circle")
                }
            }
            .controlSize(.large)
            Text("MP3, WAV, AIFF, M4A, FLAC, MP4, MOV, …")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            if model.hasVideo, let player = model.videoPlayer {
                VideoView(player: player)
                    .frame(minHeight: 160, maxHeight: .infinity)
                    .background(Color.black)
                waveforms
                    .frame(height: 240)
            } else {
                waveforms
                    .frame(maxHeight: .infinity)
            }
            Divider()
            ControlPanel(model: model)
                .padding(12)
        }
    }

    private var waveforms: some View {
        VStack(spacing: 1) {
            waveform(isOverview: false)
            waveform(isOverview: true)
                .frame(height: 44)
        }
        .background(Color.black)
    }

    private func waveform(isOverview: Bool) -> WaveformView {
        WaveformView(
            model: model,
            peaks: model.peaks,
            duration: model.duration,
            position: model.position,
            marks: model.marks,
            loopRange: model.displayedLoop,
            viewStart: model.viewStart,
            viewDuration: model.viewDuration,
            isOverview: isOverview)
    }
}

// MARK: - Controls

struct ControlPanel: View {
    @Bindable var model: PlayerModel
    @FocusState private var speedFieldFocused: Bool
    @State private var showHelp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                transport
                Spacer(minLength: 16)
                loopControls
                Spacer(minLength: 16)
                zoomControls
                Button { showHelp.toggle() } label: {
                    Image(systemName: "keyboard")
                }
                .help("Keyboard shortcuts")
                .popover(isPresented: $showHelp, arrowEdge: .top) {
                    ShortcutHelp().padding(16)
                }
            }
            HStack(spacing: 28) {
                speedControls
                pitchControls
                Spacer(minLength: 0)
                volumeControls
            }
            marksRow
        }
    }

    private var transport: some View {
        HStack(spacing: 8) {
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 22)
            }
            .help("Play / Pause (Space)")
            Button { model.returnToLastStart() } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .help("Back to last start position (Return)")
            Text("\(formatTime(model.position, decimals: 3)) / \(formatTime(model.duration, decimals: 3))")
                .font(.system(.body, design: .monospaced))
                .padding(.leading, 6)
        }
    }

    private var setSlots: [Int] {
        markSlots.filter { model.marks[$0] != nil }
    }

    private var loopControls: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $model.loopEnabled) {
                Label("Loop", systemImage: "repeat")
            }
            .toggleStyle(.button)
            .help("Toggle loop (L)")
            Picker("from", selection: $model.loopFromMark) {
                Text("Mark before playhead").tag(Int?.none)
                ForEach(setSlots, id: \.self) { Text("Mark \($0)").tag(Int?.some($0)) }
            }
            .fixedSize()
            Picker("to", selection: $model.loopToMark) {
                Text("Next mark").tag(Int?.none)
                ForEach(setSlots, id: \.self) { Text("Mark \($0)").tag(Int?.some($0)) }
            }
            .fixedSize()
        }
        .disabled(model.fileURL == nil)
    }

    private var zoomControls: some View {
        HStack(spacing: 6) {
            Button { model.zoom(by: 0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom out (⌘−)")
            Button { model.zoom(by: 2) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom in (⌘+)")
            Button("Fit") { model.zoomToFit() }
                .help("Show the whole recording (⌘0)")
            Toggle("Follow", isOn: $model.followPlayhead)
                .toggleStyle(.checkbox)
                .help("Scroll the waveform with the playhead (F)")
        }
    }

    private var speedPercent: Binding<Double> {
        Binding(get: { model.speed * 100 }, set: { model.setSpeed($0 / 100) })
    }

    private var speedControls: some View {
        HStack(spacing: 8) {
            Text("Speed")
            Slider(value: speedPercent, in: PlayerModel.minSpeed * 100...150) {
                EmptyView()
            } minimumValueLabel: {
                Text("3").font(.caption).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text("150").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 260)
            .help("↑/↓ ±1 %, ⇧ ±5 %, ⌥ ±0.1 %")
            TextField("", value: speedPercent, format: .number.precision(.fractionLength(1)))
                .frame(width: 56)
                .multilineTextAlignment(.trailing)
                .focused($speedFieldFocused)
                .onSubmit { speedFieldFocused = false }
            Text("%")
            Button("100 %") { model.setSpeed(1) }
        }
    }

    private var pitchControls: some View {
        HStack(spacing: 8) {
            Text("Pitch")
            Stepper(
                value: Binding(
                    get: { model.pitchSemitones },
                    set: { model.setPitch(semitones: $0, cents: model.pitchCents) }),
                in: -12...12
            ) {
                Text(model.pitchSemitones == 0 ? "0 st" : String(format: "%+d st", model.pitchSemitones))
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
            }
            .help("Semitones (+ / −)")
            Slider(
                value: Binding(
                    get: { model.pitchCents },
                    set: { model.setPitch(semitones: model.pitchSemitones, cents: $0) }),
                in: -50...50
            )
            .frame(width: 110)
            .help("Fine tune in cents")
            Text(model.pitchCents == 0 ? "0 ct" : String(format: "%+.0f ct", model.pitchCents))
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
            Button("Reset") { model.setPitch(semitones: 0, cents: 0) }
        }
    }

    private var volumeControls: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill")
                .foregroundStyle(.secondary)
            Slider(value: Binding(get: { model.volume }, set: { model.setVolume($0) }), in: 0...1)
                .frame(width: 110)
            Image(systemName: "speaker.wave.3.fill")
                .foregroundStyle(.secondary)
        }
        .help("Playback volume (independent of the system volume)")
    }

    private var marksRow: some View {
        HStack(spacing: 6) {
            Text("Marks")
                .padding(.trailing, 4)
            ForEach(markSlots, id: \.self) { slot in
                MarkSlotButton(slot: slot, time: model.marks[slot]) {
                    model.markKeyPressed(slot)
                }
                .contextMenu {
                    Button("Set to Current Position") { model.setMark(slot) }
                    Button("Delete") { model.deleteMark(slot) }
                        .disabled(model.marks[slot] == nil)
                }
            }
            Spacer(minLength: 8)
            Button("Clear All") { model.clearMarks() }
                .disabled(model.marks.isEmpty)
        }
    }
}

struct MarkSlotButton: View {
    let slot: Int
    let time: Double?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text("\(slot)").fontWeight(.bold)
                Text(time.map { formatTime($0, decimals: 1) } ?? "—")
                    .font(.caption)
                    .monospacedDigit()
            }
            .frame(width: 58)
        }
        .buttonStyle(.bordered)
        .tint(time == nil ? nil : .orange)
        .help(time == nil ? "Set mark \(slot) (key \(slot))" : "Play from mark \(slot) (key \(slot)) · right-click for options")
    }
}

struct ShortcutHelp: View {
    private let rows: [(String, String)] = [
        ("Space", "Play / Pause"),
        ("1 … 9, 0", "Jump to mark and play (sets the mark if it is empty)"),
        ("⇧ + number", "Set / move mark to the current position"),
        ("⌥ + number", "Delete mark"),
        ("↩", "Back to where playback was last started"),
        ("← / →", "Skip 1 s  (⇧ 5 s, ⌥ 0.1 s)"),
        ("↑ / ↓", "Speed ±1 %  (⇧ 5 %, ⌥ 0.1 %)"),
        ("+ / −", "Pitch ±1 semitone"),
        ("L", "Loop on / off"),
        ("F", "Follow playhead on / off"),
        ("⌘+ / ⌘− / ⌘0", "Zoom in / out / fit"),
        ("Scroll", "Pan the waveform"),
        ("⌘-Scroll / Pinch", "Zoom the waveform"),
        ("Click waveform", "Move playhead"),
        ("Mark flag", "Click: play · Drag: move · Right-click: delete"),
    ]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(rows, id: \.0) { key, description in
                GridRow {
                    Text(key).font(.system(.body, design: .monospaced)).fontWeight(.semibold)
                    Text(description)
                }
            }
        }
    }
}
