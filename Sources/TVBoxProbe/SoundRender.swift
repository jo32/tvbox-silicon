import AVFoundation
import Foundation
import TVCore

/// `--sound-render`: a file through Music's Sound processing as the app runs it, the tap on an audio mix
/// (Docs/music-audio-effects.md), read out by AVAssetReaderAudioMixOutput and written as 32-bit float WAV. Beside the
/// output, `<out>.json` gives the curve the settings ask for, for Scripts/check-sound-spectrum.py.
extension Probe {
    /// `settings`: words such as `rock`, `eq=3,0,0,0,0,0,0,0,0,6`, `preamp=2`, `bass=0.5`, `vocal=1`, `width=1.5`,
    /// `crossfeed=1`, `level=4`, `flat` (equalizer on, every band 0), `off` (everything off).
    static func soundRender(input: String, output: String, settings words: [String]) async throws {
        var settings = MusicSoundSettings()
        var level = 0.0
        for word in words {
            let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            // A bare word is a preset ("vocal" the preset, "vocal=0.5" the effect).
            if parts.count == 1, let preset = MusicSoundPreset.presets.first(where: { $0.id.lowercased() == word.lowercased() }) {
                settings.equalizer = true
                settings.curve = preset.curve
                settings.preset = preset.id
                continue
            }
            switch parts[0] {
            case "off": settings = MusicSoundSettings()
            case "eq":
                let bands = value.split(separator: ",").compactMap { Double($0) }
                settings.equalizer = true
                settings.curve = MusicEqualizerCurve(bands: bands, preamp: settings.curve.preamp)
                settings.preset = nil
            case "preamp":
                settings.equalizer = true
                settings.curve = MusicEqualizerCurve(bands: settings.curve.bands, preamp: Double(value) ?? 0)
            case "bass": settings.bass = Double(value) ?? 0
            case "vocal": settings.vocal = Double(value) ?? 0
            case "width": settings.width = Double(value) ?? 1
            case "crossfeed": settings.crossfeed = Double(value) ?? 0
            case "level": settings.levelling = true; level = Double(value) ?? 0
            default:
                guard let preset = MusicSoundPreset.presets.first(where: { $0.id.lowercased() == parts[0].lowercased() }) else {
                    print("unknown setting \(word)"); return
                }
                settings.equalizer = true
                settings.curve = preset.curve
                settings.preset = preset.id
            }
        }
        let asset = AVURLAsset(url: URL(fileURLWithPath: input))
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { print("no audio track"); return }
        let descriptions = try await track.load(.formatDescriptions)
        let source = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let rate = source?.mSampleRate ?? 48_000, channels = Int(source?.mChannelsPerFrame ?? 2)

        guard let processor = MusicSoundProcessor(settings: settings, level: level) else { print("no processor"); return }
        let tap = MusicAudioTap(processor: processor, measuresLoudness: true)
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
        ])
        out.audioMix = tap.audioMix(for: track)
        reader.add(out)
        guard reader.startReading() else { print("reader failed: \(reader.error.map { "\($0)" } ?? "-")"); return }

        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false) else { return }
        let file = try AVAudioFile(forWriting: URL(fileURLWithPath: output), settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let started = Date()
        var frames = 0, peak: Float = 0
        while let sample = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let count = CMSampleBufferGetNumSamples(sample)
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr,
                  let pointer, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { continue }
            buffer.frameLength = AVAudioFrameCount(count)
            pointer.withMemoryRebound(to: Float.self, capacity: count * channels) { interleaved in
                for channel in 0..<channels {
                    let target = buffer.floatChannelData![channel]
                    for frame in 0..<count {
                        let value = interleaved[frame * channels + channel]
                        target[frame] = value
                        peak = max(peak, abs(value))
                    }
                }
            }
            try file.write(from: buffer)
            frames += count
        }
        let seconds = Date().timeIntervalSince(started)
        let audio = Double(frames) / rate
        let params = MusicEqualizerDesign.parameters(settings, rate: rate, level: level)
        let frequencies = MusicEqualizerDesign.frequencies.filter { $0 < rate * 0.45 }
        let response = MusicEqualizerDesign.response(settings, at: frequencies, rate: rate)
        let report: [String: Any] = [
            "rate": rate, "channels": channels, "frames": frames, "tapRan": tap.prepared, "peak": Double(peak),
            "gain_db": params.gain_db, "level_db": params.level_db, "ceiling": MusicEqualizerDesign.ceiling, "latency": processor.latency,
            "frequencies": frequencies, "response": response, "width": settings.width, "crossfeed": settings.crossfeed,
            "equalizer": settings.equalizer, "preamp": settings.equalizer ? settings.curve.preamp : 0,
            "effects": settings.effectsOn,
            "loudness": tap.meter?.integrated ?? NSNull(), "realtime": seconds > 0 ? audio / seconds : 0.0,
        ]
        let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: URL(fileURLWithPath: output + ".json"))
        print(String(format: "rendered %.1fs of %@ at %.0f Hz x%d in %.2fs (%.0fx real time), tap ran: %@, peak %.4f, input loudness %@",
                     audio, (input as NSString).lastPathComponent, rate, channels, seconds, seconds > 0 ? audio / seconds : 0.0,
                     tap.prepared ? "yes" : "NO", peak, tap.meter?.integrated.map { String(format: "%.2f LUFS", $0) } ?? "-"))
    }
}
