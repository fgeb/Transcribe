import AVFoundation

/// Min/max summary of the audio used to draw the waveform.
struct Peaks: Sendable {
    let id = UUID()
    let framesPerBin: Int
    let sampleRate: Double
    /// Per-bin minimum / maximum sample value, normalized to -1...1.
    let mins: [Float]
    let maxs: [Float]

    var secondsPerBin: Double { Double(framesPerBin) / sampleRate }
}

struct DecodedAudio: Sendable {
    /// Uncompressed copy of the audio track, used for playback.
    let pcmURL: URL
    let sampleRate: Double
    let frameCount: Int64
    let hasVideo: Bool
    let peaks: Peaks
}

enum DecodeError: LocalizedError {
    case noAudioTrack
    case unsupportedFormat
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: "The file does not contain an audio track."
        case .unsupportedFormat: "The audio format is not supported."
        case .readFailed(let reason): "Reading the audio failed: \(reason)"
        }
    }
}

/// Extracts the audio track of any audio or video file into a temporary PCM file
/// and computes the waveform peaks in the same pass.
enum AudioDecoder {
    static let framesPerBin = 64

    static var tempDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Transcribe", isDirectory: true)
    }

    static func decode(url: URL) async throws -> DecodedAudio {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw DecodeError.noAudioTrack
        }
        let hasVideo = try await !asset.loadTracks(withMediaType: .video).isEmpty

        var sampleRate = 44_100.0
        var sourceChannels = 2
        if let description = try await track.load(.formatDescriptions).first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            if asbd.mSampleRate > 0 { sampleRate = asbd.mSampleRate }
            sourceChannels = Int(asbd.mChannelsPerFrame)
        }
        let channels = sourceChannels >= 2 ? 2 : 1

        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
        ]
        if sourceChannels > 2 {
            // Downmix surround tracks to stereo.
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            settings[AVChannelLayoutKey] = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output),
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels))
        else { throw DecodeError.unsupportedFormat }
        reader.add(output)

        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        let pcmURL = tempDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        var outFile: AVAudioFile? = try AVAudioFile(
            forWriting: pcmURL, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)

        guard reader.startReading() else {
            throw DecodeError.readFailed(reader.error?.localizedDescription ?? "unknown error")
        }

        var mins: [Float] = []
        var maxs: [Float] = []
        var binMin = Float.infinity
        var binMax = -Float.infinity
        var binCount = 0
        var totalFrames: Int64 = 0
        var scratch: [Float] = []

        do {
            while let sampleBuffer = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
                let frames = CMBlockBufferGetDataLength(block) / (4 * channels)
                guard frames > 0 else { continue }
                let sampleCount = frames * channels
                if scratch.count < sampleCount { scratch = [Float](repeating: 0, count: sampleCount) }
                let status = scratch.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: sampleCount * 4, destination: $0.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr,
                      let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
                else { throw DecodeError.readFailed("could not copy sample data") }
                pcm.frameLength = AVAudioFrameCount(frames)
                let destination = pcm.floatChannelData!

                scratch.withUnsafeBufferPointer { source in
                    for frame in 0..<frames {
                        for channel in 0..<channels {
                            let value = source[frame * channels + channel]
                            destination[channel][frame] = value
                            if value < binMin { binMin = value }
                            if value > binMax { binMax = value }
                        }
                        binCount += 1
                        if binCount == framesPerBin {
                            mins.append(binMin)
                            maxs.append(binMax)
                            binMin = .infinity
                            binMax = -.infinity
                            binCount = 0
                        }
                    }
                }
                try outFile?.write(from: pcm)
                totalFrames += Int64(frames)
            }
            if binCount > 0 {
                mins.append(binMin)
                maxs.append(binMax)
            }
            guard reader.status == .completed else {
                throw DecodeError.readFailed(reader.error?.localizedDescription ?? "unknown error")
            }
            guard totalFrames > 0 else { throw DecodeError.noAudioTrack }
        } catch {
            reader.cancelReading()
            outFile = nil
            try? FileManager.default.removeItem(at: pcmURL)
            throw error
        }
        outFile = nil  // closes the file

        // Normalize so quiet recordings still show a readable waveform.
        let peak = max(maxs.max() ?? 0, -(mins.min() ?? 0))
        if peak > 0.0001 {
            let gain = 1 / peak
            mins = mins.map { $0 * gain }
            maxs = maxs.map { $0 * gain }
        }

        return DecodedAudio(
            pcmURL: pcmURL,
            sampleRate: sampleRate,
            frameCount: totalFrames,
            hasVideo: hasVideo,
            peaks: Peaks(framesPerBin: framesPerBin, sampleRate: sampleRate, mins: mins, maxs: maxs))
    }
}
