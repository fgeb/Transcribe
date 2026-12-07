# Transcribe

A macOS app for learning music by ear. Open an audio or video file (or record one), slow it down, change its pitch, and loop parts of it on a zoomable waveform.

- Change the speed without changing the pitch, and the pitch in semitones and cents
- Loop a section, set marks, and jump back to where playback last started
- Zoomable waveform that can follow the playhead
- Plays video files as well as audio
- Records from the microphone

Requires macOS 14 (Sonoma) or later. A single download runs on every Apple Silicon Mac and on Intel Macs.

## Install

1. Download **Transcribe.dmg** from the [latest release](https://github.com/fgeb/Transcribe/releases/latest).
2. Open the DMG and drag **Transcribe** into the **Applications** folder.
3. Open Transcribe from Applications.

### "Apple could not verify Transcribe…"

The app is not notarized by Apple, so macOS blocks it the first time you open it. To allow it once:

1. Open Transcribe and click **Done** in the warning.
2. Go to **System Settings → Privacy & Security** and scroll down to the message about Transcribe.
3. Click **Open Anyway** and confirm with your password or Touch ID.

On macOS 14 you can instead right-click the app in Applications, choose **Open**, then **Open** again.

Or run this in Terminal once, after copying the app to Applications:

```sh
xattr -dr com.apple.quarantine /Applications/Transcribe.app
```

The first time you record, macOS asks for microphone access. You can change this later under **System Settings → Privacy & Security → Microphone**.

## Build from source

You need Xcode 16 or later.

```sh
git clone https://github.com/fgeb/Transcribe.git
cd Transcribe
open Transcribe.xcodeproj   # then press ⌘R
```

To build the installer DMG (a universal app for Apple Silicon and Intel), run:

```sh
./scripts/make-dmg.sh
```

It writes `build/Transcribe.dmg`. Building it arranges the DMG window through Finder, so macOS may ask once whether Terminal may control Finder.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| Space | Play / pause |
| ↩ | Back to the last start position |
| L | Loop on / off |
| F | Follow the playhead |
| ⌘O | Import a file |
| ⌘R | Start / stop recording |
| ⌘+ / ⌘− / ⌘0 | Zoom in / out / to fit |
