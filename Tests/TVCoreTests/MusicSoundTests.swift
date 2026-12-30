import AVFoundation
import Foundation
import Testing
@testable import TVCore
import TVMedia

/// Runs audio through the sound processor offline, block by block as the tap does, non-interleaved.
private struct Rig {
    let processor: MusicSoundProcessor
    let rate: Double
    let channels: Int

    init(_ settings: MusicSoundSettings, rate: Double = 48_000, channels: Int = 2, level: Double = 0, neutral: Bool = false) {
        processor = MusicSoundProcessor(settings: settings, level: level, startsNeutral: neutral)!
        self.rate = rate
        self.channels = channels
        processor.prepare(rate: rate, channels: channels)
    }

    /// Processes `input` (per channel) in blocks of `block` frames from item time `start`; `between` runs before each block.
    func run(_ input: [[Float]], block: Int = 512, start: Double = 0, between: ((Int) -> Void)? = nil) -> [[Float]] {
        let frames = input[0].count
        var output = input
        let list = AudioBufferList.allocate(maximumBuffers: channels)
        defer { free(list.unsafeMutablePointer) }
        let buffers = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
        defer { buffers.forEach { $0.deallocate() } }
        var offset = 0
        while offset < frames {
            let n = min(block, frames - offset)
            between?(offset)
            for c in 0..<channels {
                for i in 0..<n { buffers[c][i] = input[c][offset + i] }
                list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: buffers[c])
            }
            processor.process(list.unsafeMutablePointer, frames: n, start: start + Double(offset) / rate)
            for c in 0..<channels { for i in 0..<n { output[c][offset + i] = buffers[c][i] } }
            offset += n
        }
        return output
    }
}

private func sine(_ frequency: Double, amplitude: Double, seconds: Double, rate: Double, phase: Double = 0) -> [Float] {
    (0..<Int(seconds * rate)).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate + phase)) }
}

/// The amplitude of `frequency` in `signal[from...]`, by least squares on a sine and a cosine.
private func amplitude(of frequency: Double, in signal: [Float], from: Int, rate: Double) -> Double {
    var ss = 0.0, cc = 0.0, sc = 0.0, ys = 0.0, yc = 0.0
    for n in from..<signal.count {
        let w = 2 * .pi * frequency * Double(n) / rate
        let s = sin(w), c = cos(w), y = Double(signal[n])
        ss += s * s; cc += c * c; sc += s * c; ys += y * s; yc += y * c
    }
    let det = ss * cc - sc * sc
    let a = (ys * cc - yc * sc) / det, b = (yc * ss - ys * sc) / det
    return (a * a + b * b).squareRoot()
}

/// Pink noise (Paul Kellett's filter), peak-normalised to `peak`.
private func pinkNoise(seconds: Double, rate: Double, peak: Double, seed: UInt64) -> [Float] {
    var generator = SeededGenerator(seed: seed)
    var b = [Double](repeating: 0, count: 7)
    var out = [Double]()
    for _ in 0..<Int(seconds * rate) {
        let white = Double.random(in: -1...1, using: &generator)
        b[0] = 0.99886 * b[0] + white * 0.0555179; b[1] = 0.99332 * b[1] + white * 0.0750759
        b[2] = 0.96900 * b[2] + white * 0.1538520; b[3] = 0.86650 * b[3] + white * 0.3104856
        b[4] = 0.55000 * b[4] + white * 0.5329522; b[5] = -0.7616 * b[5] - white * 0.0168980
        out.append(b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + white * 0.5362)
        b[6] = white * 0.115926
    }
    let top = out.map(abs).max() ?? 1
    return out.map { Float($0 / top * peak) }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private func settings(_ bands: [Double], preamp: Double = 0) -> MusicSoundSettings {
    var settings = MusicSoundSettings()
    settings.equalizer = true
    settings.curve = MusicEqualizerCurve(bands: bands, preamp: preamp)
    settings.preset = nil
    return settings
}

@Suite("Music sound processing")
struct MusicSoundTests {
    @Test("Off, the processor leaves every sample as it was, with no delay")
    func offIsUntouched() {
        let input = [pinkNoise(seconds: 0.5, rate: 48_000, peak: 1.2, seed: 1), pinkNoise(seconds: 0.5, rate: 48_000, peak: 0.9, seed: 2)]
        let output = Rig(MusicSoundSettings()).run(input)
        #expect(output == input)
    }

    @Test("A flat equalizer with neutral effects is bit-identical, only delayed by the limiter's look-ahead")
    func flatIsBitIdentical() {
        for rate in [44_100.0, 48_000, 96_000] {
            // Overs above full scale stay as they were too: nothing is limited when nothing is boosted.
            let input = [pinkNoise(seconds: 0.5, rate: rate, peak: 1.3, seed: 3), pinkNoise(seconds: 0.5, rate: rate, peak: 0.7, seed: 4)]
            var flat = settings(Array(repeating: 0, count: 10))
            flat.width = 1; flat.bass = 0
            let rig = Rig(flat, rate: rate)
            let latency = rig.processor.latency
            #expect(latency > 0 && Double(latency) / rate < 0.002)
            let output = rig.run(input, block: 333)
            for c in 0..<2 {
                let shifted = Array(input[c][0..<(input[c].count - latency)])
                #expect(Array(output[c][latency...]) == shifted, "rate \(rate) channel \(c)")
            }
        }
    }

    @Test("Nothing comes out above the ceiling, every preset at its most and every effect up")
    func noOvers() {
        let rate = 48_000.0
        let noise = [pinkNoise(seconds: 1, rate: rate, peak: 1, seed: 11), pinkNoise(seconds: 1, rate: rate, peak: 1, seed: 12)]
        var curves = MusicSoundPreset.presets.map { preset in preset.curve.bands.map { $0 * 2 } }
        curves.append(Array(repeating: 12, count: 10))
        for bands in curves {
            var sound = settings(bands, preamp: 12)
            sound.bass = 1; sound.vocal = 1; sound.width = 2; sound.crossfeed = 0; sound.levelling = true
            let output = Rig(sound, rate: rate, level: 6).run(noise)
            let peak = output.flatMap { $0 }.map { abs(Double($0)) }.max() ?? 0
            #expect(peak <= MusicEqualizerDesign.ceiling + 1e-6, "peak \(peak) for \(bands)")
            #expect(peak > 0.5)
        }
        // A full-scale low sine into +12 dB of bass.
        var bass = settings([12, 12, 12, 0, 0, 0, 0, 0, 0, 0], preamp: 12)
        bass.bass = 1
        let low = sine(50, amplitude: 1, seconds: 0.5, rate: rate)
        let out = Rig(bass, rate: rate).run([low, low])
        #expect((out.flatMap { $0 }.map { abs(Double($0)) }.max() ?? 0) <= MusicEqualizerDesign.ceiling + 1e-6)
    }

}

@Suite("Music loudness")
struct MusicLoudnessTests {
    private func measure(_ channels: [[Float]], rate: Double) -> MusicLoudnessMeasure? {
        let meter = MusicLoudnessMeter()!
        meter.prepare(rate: rate, channels: channels.count)
        let list = AudioBufferList.allocate(maximumBuffers: channels.count)
        defer { free(list.unsafeMutablePointer) }
        let block = 1000
        let buffers = channels.map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
        defer { buffers.forEach { $0.deallocate() } }
        var offset = 0
        while offset < channels[0].count {
            let n = min(block, channels[0].count - offset)
            for c in channels.indices {
                for i in 0..<n { buffers[c][i] = channels[c][offset + i] }
                list[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: buffers[c])
            }
            meter.add(list.unsafeMutablePointer, frames: n)
            offset += n
        }
        return meter.measure
    }

    @Test("A downloaded file is measured offline")
    func measureFile() async throws {
        let rate = 44_100.0
        let url = FileManager.default.temporaryDirectory.appending(path: "tone-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeWAV(url, [sine(1000, amplitude: pow(10, -20.0 / 20), seconds: 6, rate: rate)], rate: rate)
        let measured = try #require(await MusicLevelling.measure(file: url))
        // Mono counts as one channel: 3 dB under the same tone in stereo.
        #expect(abs(measured.lufs - (-23)) < 0.15)
        #expect(abs(measured.peak - pow(10, -20.0 / 20)) < 0.001)
    }
}

func writeWAV(_ url: URL, _ channels: [[Float]], rate: Double) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels.count))!
    let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                                           AVNumberOfChannelsKey: channels.count, AVLinearPCMBitDepthKey: 32,
                                                           AVLinearPCMIsFloatKey: true],
                               commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(channels[0].count))!
    buffer.frameLength = AVAudioFrameCount(channels[0].count)
    for c in channels.indices { for i in channels[c].indices { buffer.floatChannelData![c][i] = channels[c][i] } }
    try file.write(from: buffer)
}
