import SwiftUI

@main
struct TranscribeApp: App {
    @State private var model = PlayerModel()

    var body: some Scene {
        Window("Transcribe", id: "main") {
            ContentView(model: model)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import…") { model.showOpenPanel() }
                    .keyboardShortcut("o")
                Button(model.recorder.isRecording ? "Stop Recording" : "New Recording") { model.toggleRecording() }
                    .keyboardShortcut("r")
            }
            SidebarCommands()
            CommandMenu("Playback") {
                Group {
                    Button(model.isPlaying ? "Pause (Space)" : "Play (Space)") { model.togglePlay() }
                    Button("Back to Last Start (↩)") { model.returnToLastStart() }
                    Divider()
                    Button(model.loopEnabled ? "Disable Loop (L)" : "Enable Loop (L)") { model.loopEnabled.toggle() }
                    Button("Reset Speed to 100 %") { model.setSpeed(1) }
                    Button("Reset Pitch") { model.setPitch(semitones: 0, cents: 0) }
                    Divider()
                    Button("Clear All Marks") { model.clearMarks() }
                }
                .disabled(model.fileURL == nil)
            }
            CommandMenu("Waveform") {
                Group {
                    Button("Zoom In") { model.zoom(by: 2) }
                        .keyboardShortcut("+")
                    Button("Zoom Out") { model.zoom(by: 0.5) }
                        .keyboardShortcut("-")
                    Button("Zoom to Fit") { model.zoomToFit() }
                        .keyboardShortcut("0")
                    Divider()
                    Toggle("Follow Playhead (F)", isOn: $model.followPlayhead)
                }
                .disabled(model.fileURL == nil)
            }
        }
    }
}
